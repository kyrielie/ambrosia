// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import CoreML
import Foundation

// MARK: - Passage Query Embedder

/// Generates unit-normalized query embedding vectors on-device using CoreML.
///
/// Designed to execute on Apple Neural Engine (ANE) or Metal GPU in ~8-15 ms.
/// Models are loaded from `Application Support/Ambrosia/Models/`.
public actor PassageQueryEmbedder {

    public static let shared = PassageQueryEmbedder()

    public static let defaultModelName = "Qwen3-Embedding-0.6B"
    public static let defaultDimension = 1024

    private var mlModel: MLModel?
    private var loadedModelURL: URL?

    public init() {}

    // MARK: - Model Directory & Path

    public static var modelsDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent("Ambrosia/Models", isDirectory: true)
    }

    public static func expectedModelURL(modelName: String = defaultModelName) -> URL {
        modelsDirectoryURL.appendingPathComponent("\(modelName).mlmodelc")
    }

    public var isModelAvailable: Bool {
        let path = Self.expectedModelURL().path
        return FileManager.default.fileExists(atPath: path)
    }

    // MARK: - Loading

    /// Preloads the CoreML model into memory if available.
    public func loadModel(named modelName: String = defaultModelName) throws {
        let modelURL = Self.expectedModelURL(modelName: modelName)
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all // Utilizes Neural Engine, GPU, and CPU
        let loaded = try MLModel(contentsOf: modelURL, configuration: config)
        self.mlModel = loaded
        self.loadedModelURL = modelURL
    }

    // MARK: - Query Embedding

    /// Encodes a query text into a unit-normalized Float32 vector.
    ///
    /// If no CoreML model is installed, throws an error unless in mock mode.
    public func embed(
        query: String,
        targetDimension: Int = defaultDimension
    ) async throws -> [Float] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // If CoreML model is available on disk, run inference
        let model: MLModel
        if let existing = mlModel {
            model = existing
        } else {
            model = try loadAndReturnModel()
        }
        return try runInference(text: trimmed, model: model, targetDimension: targetDimension)
    }

    private func loadAndReturnModel() throws -> MLModel {
        let modelURL = Self.expectedModelURL()
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let loaded = try MLModel(contentsOf: modelURL, configuration: config)
        self.mlModel = loaded
        self.loadedModelURL = modelURL
        return loaded
    }

    private func runInference(
        text: String,
        model: MLModel,
        targetDimension: Int
    ) throws -> [Float] {
        // Prepare model input feature provider
        let inputFeature = try MLDictionaryFeatureProvider(dictionary: [
            "text": text
        ])

        let output = try model.prediction(from: inputFeature)
        guard let featureValue = output.featureValue(for: "embeddings") ?? output.featureValue(for: "var_output"),
              let multiArray = featureValue.multiArrayValue else {
            throw CocoaError(.coderValueNotFound)
        }

        return Self.extractNormalizedFloats(from: multiArray, targetDimension: targetDimension)
    }

    /// Extracts and L2-normalizes floats from an `MLMultiArray`, handling `.float16`, `.float32`, and `.double`.
    static func extractNormalizedFloats(
        from multiArray: MLMultiArray,
        targetDimension: Int
    ) -> [Float] {
        let count = min(multiArray.count, targetDimension)
        guard count > 0 else { return [] }
        let stride = multiArray.strides.last?.intValue ?? 1
        var rawFloats = [Float](repeating: 0, count: count)

        switch multiArray.dataType {
        case .float32:
            let ptr = multiArray.dataPointer.bindMemory(to: Float.self, capacity: multiArray.count * max(1, stride))
            for dimIndex in 0..<count {
                rawFloats[dimIndex] = ptr[dimIndex * stride]
            }
        case .float16:
            // Read raw IEEE 754 half bits instead of binding to `Float16`: that type is
            // unavailable on macOS x86_64 and would break the universal release build.
            let ptr = multiArray.dataPointer.bindMemory(to: UInt16.self, capacity: multiArray.count * max(1, stride))
            for dimIndex in 0..<count {
                rawFloats[dimIndex] = Self.floatFromHalfBits(ptr[dimIndex * stride])
            }
        case .double:
            let ptr = multiArray.dataPointer.bindMemory(to: Double.self, capacity: multiArray.count * max(1, stride))
            for dimIndex in 0..<count {
                rawFloats[dimIndex] = Float(ptr[dimIndex * stride])
            }
        default:
            for dimIndex in 0..<count {
                rawFloats[dimIndex] = multiArray[dimIndex].floatValue
            }
        }

        return Self.normalize(rawFloats)
    }

    // MARK: - Half-Precision Conversion

    /// Converts IEEE 754 binary16 bits to `Float` without using Swift's `Float16`,
    /// which is unavailable on macOS x86_64. Handles zeros, subnormals, infinities and NaN.
    static func floatFromHalfBits(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exponent = UInt32((bits >> 10) & 0x1F)
        let mantissa = UInt32(bits & 0x03FF)
        if exponent == 0x1F {
            return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13))
        }
        if exponent == 0 {
            if mantissa == 0 { return Float(bitPattern: sign) }
            // Subnormal half: mantissa * 2^-24 (0x3380_0000 is 2^-24); exact in Float.
            let magnitude = Float(mantissa) * Float(bitPattern: 0x3380_0000)
            return sign == 0 ? magnitude : -magnitude
        }
        // Normal half: rebias exponent from 15 to 127 (+112), widen mantissa 10 -> 23 bits.
        return Float(bitPattern: sign | ((exponent + 112) << 23) | (mantissa << 13))
    }

    // MARK: - Normalization SIMD

    /// L2-normalizes a float vector using Accelerate vDSP.
    public static func normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSquares: Float = 0
        vDSP_svesq(vector, 1, &sumSquares, vDSP_Length(vector.count))
        let norm = sqrt(sumSquares)
        guard norm > 0 else { return vector }
        var result = [Float](repeating: 0, count: vector.count)
        var scale = 1.0 / norm
        vDSP_vsmul(vector, 1, &scale, &result, 1, vDSP_Length(vector.count))
        return result
    }
}
