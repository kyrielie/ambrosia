// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

/// Parses and executes `ambrosia://` deep links from desktop widgets and external callers.
@MainActor
enum DeepLinkRouter {

    enum Route: Equatable {
        case book(libraryHash: String, calibreID: Int, annotationID: UUID?, offset: Int?)
        case stats
        case search
        case randomTBR
    }

    static func parse(_ url: URL) -> Route? {
        guard url.scheme?.lowercased() == "ambrosia" else { return nil }
        let host = url.host?.lowercased() ?? ""
        let pathParts = url.pathComponents.filter { $0 != "/" }

        switch host {
        case "book":
            guard pathParts.count >= 2,
                  let calibreID = Int(pathParts[1]) else { return nil }
            let libraryHash = pathParts[0]
            let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let annotationID = queryItems
                .first(where: { $0.name == "annotation" })?
                .value
                .flatMap { UUID(uuidString: $0) }
            let offset = queryItems
                .first(where: { $0.name == "offset" })?
                .value
                .flatMap { Int($0) }
            return .book(
                libraryHash: libraryHash,
                calibreID: calibreID,
                annotationID: annotationID,
                offset: offset
            )
        case "stats":
            return .stats
        case "search":
            return .search
        case "random-tbr":
            return .randomTBR
        default:
            return nil
        }
    }

    static func handle(_ url: URL, appDelegate: AppDelegate) async {
        guard let route = parse(url) else { return }
        NSApp.activate(ignoringOtherApps: true)

        switch route {
        case .stats:
            guard let session = appDelegate.session else { return }
            ReadingGoalWindowController.show(session: session)

        case .search:
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
            appDelegate.libraryWindowController?.focusSearchField(nil)

        case .randomTBR:
            await openRandomReadLater(appDelegate: appDelegate)

        case .book(let libraryHash, let calibreID, let annotationID, let offset):
            await openBook(
                libraryHash: libraryHash,
                calibreID: calibreID,
                annotationID: annotationID,
                offset: offset,
                appDelegate: appDelegate
            )
        }
    }

    private static func openBook(
        libraryHash: String,
        calibreID: Int,
        annotationID: UUID?,
        offset: Int?,
        appDelegate: AppDelegate
    ) async {
        guard let session = appDelegate.session else { return }
        if libraryHash == "sample" {
            // Placeholder widget entry clicked before the first real snapshot loaded.
            await WidgetSnapshotWriter.shared.flushNow(session: session)
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
            return
        }
        if session.activeLibraryHash != libraryHash {
            let entries = LibraryIndexManager.shared.entries()
            guard let entry = entries.first(where: { $0.hash == libraryHash }),
                  let targetURL = LibraryIndexManager.shared.resolveURL(for: entry) else {
                appDelegate.showOpenError("Could not locate the library for this widget item.")
                return
            }
            await session.open(url: targetURL)
        }

        guard let calibre = session.library,
              let book = await calibre.books(
                ids: [calibreID],
                offset: 0,
                limit: 1,
                sort: .title,
                ascending: true,
                context: "widget-deep-link"
              ).first else {
            appDelegate.showOpenError("Could not find the requested work in the library.")
            return
        }

        var resolvedAnnotation: Annotation?
        if let annotationID, let metaDB = session.metaDB {
            resolvedAnnotation = try? await metaDB.annotations(for: calibreID)
                .first(where: { $0.id == annotationID })
        }

        appDelegate.openReaderWindow(
            book: book,
            jumpToAnnotation: resolvedAnnotation,
            jumpToOffset: resolvedAnnotation == nil ? offset : nil
        )
    }

    private static func openRandomReadLater(appDelegate: AppDelegate) async {
        guard let session = appDelegate.session,
              let calibre = session.library else { return }

        let excludedIDs = session.cachedBlockedIDs
            .union(session.cachedSkippedIDs)
            .union(session.cachedDuplicateLoserIDs)
            .union(session.cachedAnthologyIDs)
        let candidateIDs = Array(session.effectiveReadLaterIDs.subtracting(excludedIDs))
        guard !candidateIDs.isEmpty else {
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
            return
        }

        let books = await calibre.books(
            ids: Array(candidateIDs.prefix(100)),
            offset: 0,
            limit: 100,
            sort: .title,
            ascending: true,
            context: "widget-random-tbr"
        )
        let ceilingLevel = WidgetRatingCeilingPreference.currentLevel()
        let ao3Map = (try? await session.metaDB?.ao3Metadata(for: books.map(\.id))) ?? [:]
        let eligible = books.filter { book in
            guard let meta = ao3Map[book.id] else { return true }
            let ceiling = WidgetRatingCeiling.allCases.first { $0.level == ceilingLevel } ?? .explicit
            return ceiling.allows(ratingRawValue: meta.rating)
        }

        if let pick = eligible.randomElement() ?? books.randomElement() {
            appDelegate.openReaderWindow(book: pick)
        }
    }
}
