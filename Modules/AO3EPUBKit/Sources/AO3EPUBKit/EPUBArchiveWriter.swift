// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ZIPFoundation

public extension Archive {
    /// Writes the mandatory uncompressed OCF `mimetype` entry as entry #1.
    func writeEPUBMimetype() throws {
        try addDataEntry(
            path: "mimetype",
            data: Data("application/epub+zip".utf8),
            compressionMethod: .none
        )
    }

    /// Writes an in-memory `Data` payload as a file entry inside the archive.
    func addDataEntry(
        path: String,
        data: Data,
        compressionMethod: CompressionMethod = .deflate
    ) throws {
        try addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: compressionMethod
        ) { position, size in
            data.subdata(in: Int(position)..<(Int(position) + size))
        }
    }
}
