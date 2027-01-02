// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

extension AppDelegate {
    // MARK: - Open from Finder / Dock & EPUB Import

    @MainActor
    func importBooksFromPanel() {
        FinderEPUBImportCoordinator.importBooksFromPanel(appDelegate: self)
    }

    @MainActor
    func presentImportTriage(urls: [URL]) {
        FinderEPUBImportCoordinator.presentImportTriage(appDelegate: self, urls: urls)
    }

    /// Consolidated URL/file open handler (on macOS, implementing
    /// `application(_:open urls:)` supersedes `openFile:` and `openFiles:`).
    func application(_ application: NSApplication, open urls: [URL]) {
        FinderEPUBImportCoordinator.handleOpenURLs(urls, appDelegate: self)
    }
}
