// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class ReaderMenuState {
    static let shared = ReaderMenuState()

    var isReaderFocused: Bool = false
    var canGoPreviousPage: Bool = false
    var canGoNextPage: Bool = false
    var canGoPreviousChapter: Bool = false
    var canGoNextChapter: Bool = false
    var isCurrentWorkLiked: Bool = false
    var isCurrentWorkInReadLater: Bool = false
    var isSeriesReader: Bool = false
    var seriesLikeState: SeriesLikeState = .none
    var seriesReadLaterState: SeriesLikeState = .none
    var libraryViewMode: LibraryViewMode = .list
    var hasSelectedLibraryBook: Bool = false
    var hasLibrarySelection: Bool = false
    var hasSelectedSeries: Bool = false
}

@MainActor
final class ReaderMenuController: NSObject {
    static let shared = ReaderMenuController()

    private var observers: [NSObjectProtocol] = []

    func startMonitoring() {
        guard observers.isEmpty else { return }

        let nc = NotificationCenter.default
        let notifications = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification
        ]

        for note in notifications {
            observers.append(nc.addObserver(
                forName: note,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    AppDelegate.shared?.updateReaderMenuState()
                }
            })
        }

        AppDelegate.shared?.updateReaderMenuState()
    }

    func stopMonitoring() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}
