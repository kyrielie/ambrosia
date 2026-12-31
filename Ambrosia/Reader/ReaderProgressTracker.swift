// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure progress, navigation-bound, and spine-href helper extracted from
/// `ReaderViewController+Progress.swift` so reader navigation invariants can be
/// unit-tested without instantiating `WKWebView`.
enum ReaderProgressTracker {

    static func normalizedSpineHref(_ href: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var components: [String] = []
        for part in trimmed.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(String(part))
            }
        }
        return components.joined(separator: "/")
    }

    static func canGoPrevious(
        mode: ReadingMode,
        currentColumn: Int,
        currentSpineIndex: Int
    ) -> Bool {
        switch mode {
        case .paginated:
            return currentColumn > 0 || currentSpineIndex > 0
        case .scroll:
            return true
        }
    }

    static func canGoNext(
        mode: ReadingMode,
        currentColumn: Int,
        totalColumns: Int,
        currentSpineIndex: Int,
        totalSpineCount: Int
    ) -> Bool {
        switch mode {
        case .paginated:
            return currentColumn + 1 < totalColumns || currentSpineIndex + 1 < totalSpineCount
        case .scroll:
            return true
        }
    }

    // swiftlint:disable:next function_parameter_count
    static func makePageProgress(
        mode: ReadingMode,
        currentColumn: Int,
        totalColumns: Int,
        currentSpineIndex: Int,
        totalSpineCount: Int,
        totalReadPercent: Double?
    ) -> ReaderPageProgress {
        ReaderPageProgress(
            mode: mode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: totalSpineCount,
            totalPercent: totalReadPercent ?? 0.0
        )
    }
}
