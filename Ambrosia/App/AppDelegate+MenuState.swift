// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation

extension AppDelegate {
    func startObservingKeyBindings() {
        withObservationTracking {
            _ = ReaderPreferences.shared.keyBindings
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncReaderMenuShortcuts()
                self?.startObservingKeyBindings()
            }
        }
    }

    // MARK: - Reader menu shortcut sync

    /// Sets `.keyEquivalent`/`.keyEquivalentModifierMask` on menu items across
    /// `NSApp.mainMenu` from `ReaderPreferences.shared.keyBindings`.
    /// Called once at launch and again whenever `keyBindings` changes, so
    /// the menu bar's displayed shortcut updates live without a relaunch.
    private struct MenuShortcutKey: Hashable {
        let menuTitle: String
        let itemTitle: String
    }

    func syncReaderMenuShortcuts() {
        guard let mainMenu = NSApp.mainMenu else {
            #if DEBUG
            AmbrosiaLog.debug("[AppDelegate] Could not locate NSApp.mainMenu for shortcut sync.")
            #endif
            return
        }
        let bindings = ReaderPreferences.shared.keyBindings
        var actionForMenuItem: [MenuShortcutKey: RebindableAction] = [:]
        for action in RebindableAction.allCases {
            for title in action.menuItemTitles {
                actionForMenuItem[MenuShortcutKey(menuTitle: action.menuTitle, itemTitle: title)] = action
            }
        }

        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            applyBindings(
                actionForMenuItem: actionForMenuItem,
                bindings: bindings,
                to: submenu,
                topMenuTitle: topItem.title
            )
        }
    }

    private func applyBindings(
        actionForMenuItem: [MenuShortcutKey: RebindableAction],
        bindings: [RebindableAction: KeyBinding],
        to menu: NSMenu,
        topMenuTitle: String
    ) {
        for item in menu.items {
            let key = MenuShortcutKey(menuTitle: topMenuTitle, itemTitle: item.title)
            if let action = actionForMenuItem[key] {
                if let binding = bindings[action] {
                    item.keyEquivalent = binding.character
                    item.keyEquivalentModifierMask = binding.keyEquivalentModifierMask
                } else {
                    item.keyEquivalent = ""
                    item.keyEquivalentModifierMask = []
                }
            }
            if let submenu = item.submenu {
                applyBindings(
                    actionForMenuItem: actionForMenuItem,
                    bindings: bindings,
                    to: submenu,
                    topMenuTitle: topMenuTitle
                )
            }
        }
    }

    // MARK: - Library & Window management

    var isReaderOrEmailViewFocused: Bool {
        guard NSApp.isActive else { return false }
        guard let keyWindow = NSApp.keyWindow, keyWindow.attachedSheet == nil else { return false }
        if let rwc = keyWindow.windowController as? ReaderWindowController {
            return rwc.readerViewController != nil
        }
        if let lwc = keyWindow.windowController as? LibraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController {
            return lvc.toolbarState.viewMode == .email && lvc.hasEmbeddedReader
        }
        return false
    }

    var activeReaderViewController: ReaderViewController? {
        guard isReaderOrEmailViewFocused, let keyWindow = NSApp.keyWindow else { return nil }
        if let rwc = keyWindow.windowController as? ReaderWindowController {
            return rwc.readerViewController
        }
        if let lwc = keyWindow.windowController as? LibraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController,
           lvc.toolbarState.viewMode == .email {
            return lvc.currentReaderVC
        }
        return nil
    }

    func updateReaderMenuState() {
        let focused = isReaderOrEmailViewFocused
        let rvc = activeReaderViewController
        ReaderMenuState.shared.isReaderFocused = focused
        ReaderMenuState.shared.canGoPreviousPage = focused && (rvc?.canGoPrevious ?? false)
        ReaderMenuState.shared.canGoNextPage = focused && (rvc?.canGoNext ?? false)
        ReaderMenuState.shared.canGoPreviousChapter = focused && (rvc?.canGoPreviousChapter ?? false)
        ReaderMenuState.shared.canGoNextChapter = focused && (rvc?.canGoNextChapter ?? false)
        if let rvc {
            ReaderMenuState.shared.isCurrentWorkLiked = session?.effectiveLikedIDs.contains(rvc.activeCalibreID) ?? false
            ReaderMenuState.shared.isCurrentWorkInReadLater = session?.effectiveReadLaterIDs.contains(rvc.activeCalibreID) ?? false
        } else {
            ReaderMenuState.shared.isCurrentWorkLiked = false
            ReaderMenuState.shared.isCurrentWorkInReadLater = false
        }
        if let lvc = libraryWindowController?.contentViewController as? LibraryViewController {
            ReaderMenuState.shared.libraryViewMode = lvc.toolbarState.viewMode
            let isLibraryKey = libraryWindowController?.window?.isKeyWindow == true
            let selected = lvc.displayController.selectedItems
            ReaderMenuState.shared.hasSelectedLibraryBook = isLibraryKey && (libraryWindowController?.currentSelectedBook != nil)
            ReaderMenuState.shared.hasLibrarySelection = isLibraryKey && !selected.isEmpty
            if isLibraryKey, selected.count == 1, case .series = selected.first {
                ReaderMenuState.shared.hasSelectedSeries = true
            } else {
                ReaderMenuState.shared.hasSelectedSeries = false
            }
        } else {
            ReaderMenuState.shared.hasSelectedLibraryBook = false
            ReaderMenuState.shared.hasLibrarySelection = false
            ReaderMenuState.shared.hasSelectedSeries = false
        }
        if let rvc, case .series(let series) = rvc.target, let session {
            ReaderMenuState.shared.isSeriesReader = focused
            ReaderMenuState.shared.seriesLikeState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked)
            ReaderMenuState.shared.seriesReadLaterState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater)
        } else {
            ReaderMenuState.shared.isSeriesReader = false
            ReaderMenuState.shared.seriesLikeState = .none
            ReaderMenuState.shared.seriesReadLaterState = .none
        }
    }

    var hasActiveReader: Bool {
        if let keyWindow = NSApp.keyWindow,
           let rwc = keyWindow.windowController as? ReaderWindowController,
           rwc.readerViewController != nil {
            return true
        }
        if ReaderWindowController.hasOpenWindows { return true }
        if let lwc = libraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController,
           lvc.toolbarState.viewMode == .email {
            return lvc.hasEmbeddedReader
        }
        return false
    }
}
