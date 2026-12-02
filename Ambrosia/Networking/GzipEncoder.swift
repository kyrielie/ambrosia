import Foundation
import Compression
import zlib

// MARK: - GzipEncoder
//
// A minimal RFC 1952 gzip encoder for HTTP `Content-Encoding: gzip` bodies.
//
// Deliberately not `NSData.compressed(using: .zlib)`: that Foundation-native
// API produces a *zlib*-framed stream (RFC 1950 — 2-byte header, Adler-32
// trailer), not a *gzip*-framed one (RFC 1952 — 10-byte header with magic
// bytes 0x1f 0x8b, CRC-32 + little-endian ISIZE trailer). `URLSession`'s
// transparent `Content-Encoding: gzip` decoding expects the latter; feeding
// it zlib framing under a `gzip` label does not round-trip. See
// docs/ambrosia-feed-transfer-phase0-findings.md for how this was found.
//
// This wraps Apple's `Compression` framework's raw-deflate output
// (`COMPRESSION_ZLIB` is Apple's naming for the raw zlib/deflate algorithm,
// not zlib *framing* — the framework emits headerless deflate here, which is
// exactly the payload a gzip envelope wants) in a hand-built gzip header and
// trailer. No third-party dependency.
enum GzipEncoder {

    enum GzipError: Error {
        case deflateFailed
    }

    /// Compresses `data` into a complete RFC 1952 gzip byte stream.
    static func gzip(_ data: Data) throws -> Data {
        let deflated = try rawDeflate(data)

        var output = Data()
        // 10-byte gzip header: magic (1f 8b), CM=8 (deflate), FLG=0,
        // MTIME=0 (not meaningful for HTTP bodies), XFL=0, OS=255 (unknown).
        output.append(contentsOf: [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        output.append(deflated)

        let crc = crc32(data)
        output.append(uint32LE(crc))
        output.append(uint32LE(UInt32(truncatingIfNeeded: data.count)))
        return output
    }

    // MARK: - Raw deflate via Compression framework

    private static func rawDeflate(_ data: Data) throws -> Data {
        if data.isEmpty {
            // Empty stored/final raw deflate block (BFINAL=1, BTYPE=01 fixed Huffman, EOB)
            return Data([0x03, 0x00])
        }
        // Deflate worst-case expansion is ~5 bytes per 16 KB block + framing.
        let dstCapacity = data.count + max(512, (data.count / 16_384 + 2) * 16)
        var dst = Data(count: dstCapacity)

        let writtenCount: Int = data.withUnsafeBytes { (srcPtr: UnsafeRawBufferPointer) -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { (dstPtr: UnsafeMutableRawBufferPointer) -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstBase, dstCapacity,
                    srcBase, data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard writtenCount > 0 else { throw GzipError.deflateFailed }
        dst.count = writtenCount
        return dst
    }

    // MARK: - CRC-32 (hardware-accelerated via zlib)

    private static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            var crc: uLong = zlib.crc32(0, nil, 0)
            var offset = 0
            let maxChunk = Int(uInt.max)
            while offset < rawBuf.count {
                let len = min(maxChunk, rawBuf.count - offset)
                crc = zlib.crc32(crc, base.advanced(by: offset), uInt(len))
                offset += len
            }
            return UInt32(truncatingIfNeeded: crc)
        }
    }

    private static func uint32LE(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 24) & 0xff)
        ])
    }
}
