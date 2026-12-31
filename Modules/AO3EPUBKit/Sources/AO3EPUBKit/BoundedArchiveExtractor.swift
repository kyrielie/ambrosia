import Foundation
import ZIPFoundation

/// Bounded ZIPFoundation extraction helpers that abort immediately when an entry
/// exceeds `maxBytes`, preventing zip-bomb RAM or disk exhaustion.
public enum BoundedArchiveExtractor {
    public enum ExtractionError: Error, LocalizedError, Sendable {
        case exceededMaxBytes(limit: Int)

        public var errorDescription: String? {
            switch self {
            case .exceededMaxBytes(let limit):
                return "Archive entry exceeded maximum allowed size of \(limit) bytes."
            }
        }
    }

    public static let defaultManifestMaxBytes = 1 * 1024 * 1024
    public static let defaultSpineHTMLMaxBytes = 20 * 1024 * 1024
    public static let defaultBackupDBMaxBytes = 512 * 1024 * 1024

    public static func extractData(
        _ entry: Entry,
        from archive: Archive,
        maxBytes: Int
    ) throws -> Data {
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            if data.count + chunk.count > maxBytes {
                throw ExtractionError.exceededMaxBytes(limit: maxBytes)
            }
            data.append(chunk)
        }
        return data
    }

    public static func extractToFile(
        _ entry: Entry,
        from archive: Archive,
        to destinationURL: URL,
        maxBytes: Int
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        var written = 0
        do {
            _ = try archive.extract(entry) { chunk in
                if written + chunk.count > maxBytes {
                    throw ExtractionError.exceededMaxBytes(limit: maxBytes)
                }
                try handle.write(contentsOf: chunk)
                written += chunk.count
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            throw error
        }
    }
}
