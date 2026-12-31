// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import os
@preconcurrency import SQLite

/// Identifies whether a library is an Ambrosia-managed standalone EPUB folder
/// or a standard Calibre-managed library.
enum LibraryMutationMode: Equatable, Sendable {
    case standalone
    case calibreManaged
}

/// Shared helpers for detecting library layout, resolving `calibredb`,
/// checking whether Calibre desktop GUI is running, and inspecting open readers.
enum CalibreCLIBridge {
    static let calibredbOverrideDefaultsKey = "calibredbCustomPath"
    static let defaultCalibredbPath = "/Applications/calibre.app/Contents/MacOS/calibredb"
    static let calibreBundleIdentifier = "net.kovidgoyal.calibre"

    /// Detects whether `rootURL` is a standalone in-place EPUB folder or a Calibre-managed library.
    static func detectMutationMode(at rootURL: URL) -> LibraryMutationMode {
        let coversDir = rootURL.appendingPathComponent(".covers")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: coversDir.path, isDirectory: &isDir), isDir.boolValue {
            return .standalone
        }

        let dbURL = rootURL.appendingPathComponent("metadata.db")
        if let conn = try? Connection(dbURL.path, readonly: true),
           let count = try? conn.scalar(
               "SELECT COUNT(*) FROM books WHERE LOWER(path) LIKE '%.epub' LIMIT 1"
           ) as? Int64,
           count > 0 {
            return .standalone
        }

        return .calibreManaged
    }

    /// Resolves an executable `calibredb` binary from user override, `/Applications/calibre.app`, or `$PATH`.
    static var userDefaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-calibre-cli") ?? .standard)
            : .standard
    }

    static func resolveCalibredbURL(customPath: String? = nil, userDefaults: UserDefaults? = nil) -> URL? {
        let fm = FileManager.default
        let defaults = userDefaults ?? Self.userDefaults
        let override = customPath ?? defaults.string(forKey: calibredbOverrideDefaultsKey)
        var candidates: [String] = []
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append(override.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        candidates.append(defaultCalibredbPath)

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("calibredb").path
                if fm.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        return nil
    }

    /// Returns true if the Calibre desktop GUI is currently running.
    static func isCalibreAppRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: calibreBundleIdentifier).isEmpty
    }

    /// Returns the set of `calibre_id`s currently open in standalone reader windows or the embedded email reader.
    @MainActor
    static func openReaderBookIDs() -> Set<Int> {
        var ids = ReaderWindowController.openBookIDs()
        if let embeddedID = LibraryRouter.shared.libraryWindowController?
            .libraryViewController?.currentReaderVC?.activeCalibreID {
            ids.insert(embeddedID)
        }
        return ids
    }

    /// Executes `calibredb` off the main actor against `libraryRoot`.
    static func runCalibredb(
        binaryURL: URL,
        libraryRoot: URL,
        arguments: [String]
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        try await runProcess(
            executableURL: binaryURL,
            arguments: ["--with-library", libraryRoot.path] + arguments
        )
    }

    /// Runs a child process while draining stdout and stderr concurrently to avoid 64 KB pipe deadlocks
    /// and terminating the process on Swift task cancellation.
    static func runProcess(
        executableURL: URL,
        arguments: [String]
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        struct ProcessState: Sendable {
            var cancelled = false
            var outData = Data()
            var errData = Data()
        }
        let state = OSAllocatedUnfairLock(initialState: ProcessState())

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let group = DispatchGroup()

                process.terminationHandler = { proc in
                    group.wait()
                    let snapshot = state.withLock { $0 }
                    let stdout = String(data: snapshot.outData, encoding: .utf8) ?? ""
                    let stderr = String(data: snapshot.errData, encoding: .utf8) ?? ""

                    if snapshot.cancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: (proc.terminationStatus, stdout, stderr))
                    }
                }

                if state.withLock({ $0.cancelled }) {
                    process.terminationHandler = nil
                    continuation.resume(throwing: CancellationError())
                    return
                }

                // Enter before process.run() so a fast-exiting process cannot
                // run terminationHandler's group.wait() before pipe readers start.
                group.enter()
                group.enter()
                do {
                    try process.run()
                    if state.withLock({ $0.cancelled }) && process.isRunning {
                        process.terminate()
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        state.withLock { $0.outData = data }
                        group.leave()
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        state.withLock { $0.errData = data }
                        group.leave()
                    }
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    group.leave()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            state.withLock { $0.cancelled = true }
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
