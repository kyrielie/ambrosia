// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import Foundation

/// Row-major, L2-normalized embedding vectors.
public struct EmbeddingMatrix: Sendable, Equatable {
    public let rows: Int
    public let dimension: Int
    private let backingValues: [Float]?
    private let mappedData: Data?
    private let mappedOffset: Int

    public var values: [Float] {
        if let backingValues { return backingValues }
        guard let mappedData, rows > 0, dimension > 0 else { return [] }
        let count = rows * dimension
        return mappedData.withUnsafeBytes { raw in
            var result = [Float](repeating: 0, count: count)
            result.withUnsafeMutableBytes { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[mappedOffset..<raw.count]))
            }
            return result
        }
    }

    public init(rows: Int, dimension: Int, values: [Float]) {
        self.rows = rows
        self.dimension = dimension
        self.backingValues = values
        self.mappedData = nil
        self.mappedOffset = 0
    }

    fileprivate init(rows: Int, dimension: Int, mappedData: Data, offset: Int) {
        self.rows = rows
        self.dimension = dimension
        self.backingValues = nil
        self.mappedData = mappedData
        self.mappedOffset = offset
    }

    fileprivate func withFloatPointer<R>(_ body: (UnsafePointer<Float>) -> R) -> R {
        if let backingValues {
            return backingValues.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else {
                    var empty: Float = 0
                    return body(&empty)
                }
                return body(base)
            }
        }
        if let mappedData {
            return mappedData.withUnsafeBytes { raw in
                let slice = UnsafeRawBufferPointer(rebasing: raw[mappedOffset..<raw.count])
                if let base = slice.baseAddress, Int(bitPattern: base) % MemoryLayout<Float>.alignment == 0 {
                    return body(base.assumingMemoryBound(to: Float.self))
                }
                let fallback = values
                return fallback.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else {
                        var empty: Float = 0
                        return body(&empty)
                    }
                    return body(base)
                }
            }
        }
        var empty: Float = 0
        return body(&empty)
    }

    fileprivate var elementCount: Int {
        if let backingValues { return backingValues.count }
        guard let mappedData, mappedData.count >= mappedOffset else { return 0 }
        return (mappedData.count - mappedOffset) / MemoryLayout<Float>.size
    }

    fileprivate func withRawPayloadBytes<R>(_ body: (UnsafeRawBufferPointer) -> R) -> R {
        if let backingValues {
            return backingValues.withUnsafeBytes(body)
        }
        if let mappedData, mappedData.count >= mappedOffset {
            return mappedData.withUnsafeBytes { raw in
                body(UnsafeRawBufferPointer(rebasing: raw[mappedOffset..<raw.count]))
            }
        }
        return body(UnsafeRawBufferPointer(start: nil, count: 0))
    }

    public static func == (lhs: EmbeddingMatrix, rhs: EmbeddingMatrix) -> Bool {
        lhs.rows == rhs.rows && lhs.dimension == rhs.dimension && lhs.values == rhs.values
    }
}

/// Binary vector store using Apple Silicon SIMD mapping and Accelerate BLAS matrix math.
public enum VectorStore {
    private static let magic: UInt32 = 0x4C46_5631 // "LFV1"

    public static func read(from url: URL) -> EmbeddingMatrix? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 12 else { return nil }
        let header: (fileMagic: UInt32, rows: Int, dimension: Int) = data.withUnsafeBytes { raw in
            (
                raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self),
                Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
                Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            )
        }
        guard header.fileMagic == magic else { return nil }
        let (elemCount, ov1) = header.rows.multipliedReportingOverflow(by: header.dimension)
        guard !ov1 else { return nil }
        let (payloadBytes, ov2) = elemCount.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
        guard !ov2 else { return nil }
        let (expectedCount, ov3) = payloadBytes.addingReportingOverflow(12)
        guard !ov3, data.count == expectedCount else { return nil }
        return EmbeddingMatrix(rows: header.rows, dimension: header.dimension, mappedData: data, offset: 12)
    }

    public static func write(_ matrix: EmbeddingMatrix, to url: URL) throws {
        guard matrix.rows >= 0,
              matrix.dimension >= 0,
              matrix.rows <= Int(UInt32.max),
              matrix.dimension <= Int(UInt32.max) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let (expectedElements, overflow) = matrix.rows.multipliedReportingOverflow(by: matrix.dimension)
        guard !overflow, matrix.elementCount == expectedElements else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var data = Data()
        let (payloadBytes, byteOverflow) = expectedElements.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
        guard !byteOverflow else { throw CocoaError(.fileWriteInvalidFileName) }
        data.reserveCapacity(12 + payloadBytes)
        for value in [magic, UInt32(matrix.rows), UInt32(matrix.dimension)] {
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        matrix.withRawPayloadBytes { data.append(contentsOf: $0) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Evaluates cosine similarities for all rows in matrix against a unit-normalized query vector
    /// using Apple Accelerate `vDSP_mmul`.
    public static func cosineSimilarities(matrix: EmbeddingMatrix, query: [Float]) -> [Float] {
        guard matrix.rows > 0, matrix.dimension == query.count else { return [] }
        var scores = [Float](repeating: 0, count: matrix.rows)
        matrix.withFloatPointer { matrixPtr in
            vDSP_mmul(
                matrixPtr, 1,
                query, 1,
                &scores, 1,
                vDSP_Length(matrix.rows), 1, vDSP_Length(matrix.dimension)
            )
        }
        return scores
    }
}
