// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import Foundation

/// Parses and executes `ambrosia://` deep links from desktop widgets and external callers.
@MainActor
enum DeepLinkRouter {

    enum Route: Equatable {
        case book(libraryHash: String, calibreID: Int, annotationID: UUID?, offset: Int?)
        case stats
        case search(libraryHash: String?, tag: String?)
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
            let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let libraryHash = queryItems.first(where: { $0.name == "library" })?.value
            let tag = queryItems.first(where: { $0.name == "tag" })?.value
            return .search(libraryHash: libraryHash, tag: tag)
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

        case .search(let libraryHash, let tag):
            if let libraryHash,
               let session = appDelegate.session,
               session.activeLibraryHash != libraryHash,
               let entry = LibraryIndexManager.shared.entries().first(where: { $0.hash == libraryHash }),
               let targetURL = LibraryIndexManager.shared.resolveURL(for: entry) {
                await session.open(url: targetURL)
            }
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
            if let tag, !tag.isEmpty,
               let toolbarState = appDelegate.libraryWindowController?.toolbarStateForCommands {
                applyTagFilter(tag, to: toolbarState)
            } else {
                appDelegate.libraryWindowController?.focusSearchField(nil)
            }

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
            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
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

    static func applyTagFilter(_ tag: String, to toolbarState: LibraryToolbarState) {
        applyFieldFilter(.tag, op: .equals, value: tag, to: toolbarState)
    }

    static func applyFieldFilter(
        _ field: FilterField,
        op: FilterOperator = .equals,
        value: String,
        to toolbarState: LibraryToolbarState
    ) {
        toolbarState.searchText = ""
        toolbarState.activeFilterResult = nil
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(
                rules: [FilterRule(field: field, op: op, value: value)],
                conjunction: .and
            )
        ]
        toolbarState.filterExpression = expr
    }

    static func openLibraryFilter(
        field: FilterField,
        op: FilterOperator = .equals,
        value: String,
        appDelegate: AppDelegate
    ) {
        NSApp.activate(ignoringOtherApps: true)
        appDelegate.libraryWindowController?.showWindow(nil)
        appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
        if let toolbarState = appDelegate.libraryWindowController?.toolbarStateForCommands {
            applyFieldFilter(field, op: op, value: value, to: toolbarState)
        }
    }

    /// Routes an AO3 link clicked inside the reader to Ambrosia's local copy or library search
    /// when possible, falling back to the external browser for unowned works/series or links
    /// pointing to the currently open work (such as "Read on AO3").
    static func routeAO3Link(
        _ url: URL,
        currentCalibreID: Int?,
        appDelegate: AppDelegate,
        onOpenLocalBook: ((CalibreBook) -> Void)? = nil
    ) async {
        guard let destination = AO3LinkParser.parse(url) else {
            NSWorkspace.shared.open(url)
            return
        }

        let session = appDelegate.session
        switch destination {
        case .tag(let rawTag):
            let resolvedTag: String
            if let metaDB = session?.metaDB {
                resolvedTag = await metaDB.canonicalTerm(for: rawTag)
            } else {
                resolvedTag = rawTag
            }
            if await hasLocalFilterMatches(field: .tag, op: .equals, value: resolvedTag, session: session) {
                openLibraryFilter(field: .tag, op: .equals, value: resolvedTag, appDelegate: appDelegate)
            } else {
                NSWorkspace.shared.open(url)
            }

        case .work(let workID, _):
            guard let calibre = session?.library else {
                NSWorkspace.shared.open(url)
                return
            }
            let workIDMap = await calibre.ao3WorkIDEntries(matching: workID)
            let duplicateLosers = await calibre.duplicateLoserIDCache
            guard let targetID = AO3LinkParser.preferredLocalCalibreID(
                forWorkID: workID,
                currentCalibreID: currentCalibreID,
                workIDMap: workIDMap,
                duplicateLosers: duplicateLosers
            ),
                  let book = await calibre.books(
                    ids: [targetID],
                    offset: 0,
                    limit: 1,
                    sort: .title,
                    ascending: true,
                    context: "ao3-link-route"
                  ).first else {
                NSWorkspace.shared.open(url)
                return
            }
            if let onOpenLocalBook {
                onOpenLocalBook(book)
            } else {
                appDelegate.openReaderWindow(book: book)
            }

        case .series(let seriesID):
            if let metaDB = session?.metaDB,
               let seriesName = try? await metaDB.fetchSeriesName(forAO3SeriesID: seriesID),
               !seriesName.isEmpty,
               await hasLocalFilterMatches(field: .series, op: .equals, value: seriesName, session: session) {
                openLibraryFilter(field: .series, op: .equals, value: seriesName, appDelegate: appDelegate)
            } else {
                NSWorkspace.shared.open(url)
            }

        case .author(let authorName):
            if await hasLocalFilterMatches(field: .authorName, op: .contains, value: authorName, session: session) {
                openLibraryFilter(field: .authorName, op: .contains, value: authorName, appDelegate: appDelegate)
            } else {
                NSWorkspace.shared.open(url)
            }

        case .collection:
            NSWorkspace.shared.open(url)
        }
    }

    private static func hasLocalFilterMatches(
        field: FilterField,
        op: FilterOperator,
        value: String,
        session: LibrarySession?
    ) async -> Bool {
        guard let session else { return false }
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(
                rules: [FilterRule(field: field, op: op, value: value)],
                conjunction: .and
            )
        ]
        let matches = await WidgetSnapshotWriter.shared.evaluateFilterIDs(
            expression: expr,
            session: session,
            excludedIDs: []
        )
        return !matches.isEmpty
    }

    static func filterEligibleReadLaterIDs(
        bookIDs: [Int],
        ratingsByID: [Int: String?],
        ceiling: WidgetRatingCeiling
    ) -> [Int] {
        bookIDs.filter { id in
            guard let rating = ratingsByID[id] else { return true }
            return ceiling.allows(ratingRawValue: rating)
        }
    }

    private static func waitForSnapshotsReadyIfNeeded(
        session: LibrarySession,
        timeoutNanoseconds: UInt64 = 3_000_000_000
    ) async {
        guard !session.snapshotsReady else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var didResume = false
            let center = NotificationCenter.default
            var observer: NSObjectProtocol?
            let finish: @MainActor () -> Void = {
                guard !didResume else { return }
                didResume = true
                if let observer {
                    center.removeObserver(observer)
                }
                continuation.resume()
            }
            observer = center.addObserver(
                forName: .librarySnapshotsDidBecomeReady,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    if session.snapshotsReady { finish() }
                }
            }
            // Re-check after subscribing so a notification posted in the gap is never missed.
            if session.snapshotsReady {
                finish()
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                finish()
            }
        }
    }

    private static func openRandomReadLater(appDelegate: AppDelegate) async {
        guard let session = appDelegate.session else { return }
        await waitForSnapshotsReadyIfNeeded(session: session)
        guard let calibre = session.library else { return }

        let prefs = ReaderPreferences.shared
        var excludedIDs = Set<Int>()
        if prefs.hideBlockedBooks {
            excludedIDs.formUnion(session.cachedBlockedIDs)
        }
        if !prefs.showSkippedCollection {
            excludedIDs.formUnion(session.cachedSkippedIDs)
        }
        if prefs.hideDuplicateBooks {
            excludedIDs.formUnion(session.cachedDuplicateLoserIDs)
        }
        if prefs.hideAnthologyBooks {
            excludedIDs.formUnion(session.cachedAnthologyIDs)
        }
        var filteredIDs = await WidgetSnapshotWriter.shared.evaluateFilterIDs(
            expression: WidgetPreferences.bookFilter,
            session: session,
            excludedIDs: excludedIDs
        )
        if prefs.hideNonAO3PublisherBooks, !session.cachedAO3PublisherIDs.isEmpty {
            filteredIDs = filteredIDs.filter { session.cachedAO3PublisherIDs.contains($0) }
        }
        let candidateIDs = filteredIDs.shuffled()
        guard !candidateIDs.isEmpty else {
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
            return
        }

        let sampledIDs = Array(candidateIDs.prefix(100))
        let books = await calibre.books(
            ids: sampledIDs,
            offset: 0,
            limit: 100,
            sort: .title,
            ascending: true,
            context: "widget-random-tbr"
        )
        let ceiling = WidgetRatingCeilingPreference.current()
        let ao3Map = (try? await session.metaDB?.ao3Metadata(for: books.map(\.id))) ?? [:]
        let ratingsByID = ao3Map.mapValues { $0.rating }
        let eligibleIDs = Set(filterEligibleReadLaterIDs(
            bookIDs: books.map(\.id),
            ratingsByID: ratingsByID,
            ceiling: ceiling
        ))
        let eligible = books.filter { eligibleIDs.contains($0.id) }

        if let pick = eligible.randomElement() {
            appDelegate.openReaderWindow(book: pick)
        } else {
            appDelegate.libraryWindowController?.showWindow(nil)
            appDelegate.libraryWindowController?.window?.makeKeyAndOrderFront(nil)
        }
    }
}
