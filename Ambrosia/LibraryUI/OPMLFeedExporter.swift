// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Handles current-search snapshot publishing and OPML export/save/share flows
/// for `LocalFeedServer`, keeping file I/O and AppKit panels out of
/// `LibraryWindowController+ReaderForwarding.swift`.
@MainActor
enum OPMLFeedExporter {

    /// Builds the calibre IDs and label for the current search, writing a
    /// frozen snapshot to UserDefaults so `/feed/search.xml` serves it.
    static func publishCurrentSearchSnapshot(
        session: LibrarySession?,
        toolbarState: LibraryToolbarState?
    ) async {
        guard let session else { return }
        let label: String
        if let ts = toolbarState, !ts.searchText.isEmpty {
            label = ts.searchText
        } else if let ts = toolbarState, ts.filterExpression.hasCompleteRules {
            label = FilterSummary.humanReadable(expression: ts.filterExpression)
        } else {
            label = "All books"
        }
        let ids: [Int]
        if let result = toolbarState?.activeFilterResult {
            if result.isSQLBacked {
                let searchQuery = toolbarState?.searchText.isEmpty == false
                    ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                    : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
                ids = await session.library?.fetchAllMatchingIDs(
                    query: searchQuery,
                    filter: toolbarState?.filterExpression,
                    restrictIDs: nil
                ) ?? []
            } else {
                ids = result.calibreIDs
            }
        } else {
            let searchQuery = toolbarState?.searchText.isEmpty == false
                ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
            ids = await session.library?.fetchAllMatchingIDs(
                query: searchQuery,
                filter: nil,
                restrictIDs: nil
            ) ?? []
        }
        let libHash = session.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
        let expandedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: ids,
            shouldGroupSeriesRows: toolbarState?.groupBySeries ?? false,
            filter: toolbarState?.filterExpression,
            library: session.library,
            metaDB: session.metaDB
        )
        CurrentSearchSnapshot.publish(calibreIDs: expandedIDs, label: label, libraryHash: libHash)
    }

    static func exportOPML(
        feedServer: LocalFeedServer,
        anchorView: NSView,
        presentingAlertsOn window: NSWindow?
    ) {
        Task { @MainActor in
            guard let tmp = await writeOPMLToTemporaryFile(
                feedServer: feedServer,
                presentingAlertsOn: window
            ) else { return }
            let picker = NSSharingServicePicker(items: [tmp as NSURL])
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        }
    }

    static func saveOPML(feedServer: LocalFeedServer, window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml]
        panel.nameFieldStringValue = "ambrosia-feeds.opml"
        panel.message = "Choose a location to save the OPML export."
        panel.prompt = "Save"

        guard let sheetWindow = window?.attachedSheet else {
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    await writeOPML(feedServer: feedServer, to: url, presentingAlertsOn: window)
                }
            }
            return
        }
        panel.beginSheetModal(for: sheetWindow) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                await writeOPML(feedServer: feedServer, to: url, presentingAlertsOn: window)
            }
        }
    }

    @discardableResult
    static func writeOPML(
        feedServer: LocalFeedServer,
        to url: URL,
        presentingAlertsOn window: NSWindow?
    ) async -> Bool {
        let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
        let opml = await feedServer.generateOPML(baseURL: baseURL)
        do {
            try opml.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            #if DEBUG
            AmbrosiaLog.debug("OPML export failed: \(error)")
            #endif
            let alert = NSAlert()
            alert.messageText = "Export Failed"
            alert.informativeText = "The OPML file could not be written: \(error.localizedDescription)"
            _ = await WindowSheetPresenter.presentAlert(alert, for: window)
            return false
        }
    }

    static func writeOPMLToTemporaryFile(
        feedServer: LocalFeedServer,
        presentingAlertsOn window: NSWindow?
    ) async -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-feeds.opml")
        return await writeOPML(feedServer: feedServer, to: tmp, presentingAlertsOn: window) ? tmp : nil
    }
}
