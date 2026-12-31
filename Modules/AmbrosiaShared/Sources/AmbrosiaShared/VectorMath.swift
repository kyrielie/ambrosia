// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import Foundation

/// Shared SIMD vector math utilities for semantic and passage embeddings.
public enum VectorMath {
    /// L2-normalizes a float vector using Accelerate vDSP.
    /// Returns an empty array for empty input and the original vector if its norm is zero.
    public static func l2Normalize(_ vector: [Float]) -> [Float] {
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
