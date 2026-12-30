import Foundation
import os
import AppKit
import OSLog

let exportLogger = Logger(subsystem: "com.ambrosia.app", category: "Export")

// MARK: - §3b: Tag export options

/// Controls which tag categories appear in the CSV "Tags" column.
/// Defaults: all AO3 structural tags on; freeform off (avoids noise).
struct TagExportOptions {
    var includeFandom       = true
    var includeRelationship = true
    var includeCharacter    = true
    var includeCategory     = true   // from Calibre tags, via AO3TagKind.classify
    var includeRating       = true   // from Calibre tags, via AO3TagKind.classify
    var includeWarning      = true   // from Calibre tags, via AO3TagKind.classify
    var includeFreeform     = false  // AO3 "Additional Tags" — off by default
}

/// §3b: Assemble the tag list for one book using the selected categories.
/// Fandoms/relationships/characters come from AO3MetadataRecord (extracted fields).
/// Rating/warning/category come from Calibre's tag table, classified via AO3TagKind.
/// Because §2 gives those buckets their own dedicated CSV columns, the Tags column
/// in the CSV carries whatever subset the user has opted into — freeform by default off.
func filteredTagsForExport(book: CalibreBook,
                           ao3: AO3MetadataRecord?,
                           options: TagExportOptions) -> [String] {
    var result: [String] = []
    if options.includeFandom, let ao3 { result += ao3.fandoms }
    if options.includeRelationship, let ao3 { result += ao3.relationships }
    if options.includeCharacter, let ao3 { result += ao3.characters }
    if options.includeFreeform, let ao3 { result += ao3.additionalTags }
    // Classify Calibre tags so we can separate rating/warning/category from freeform.
    let buckets = AO3TagBuckets.from(tags: book.tags)
    if options.includeCategory { result += buckets.categories }
    if options.includeRating { result += buckets.ratings }
    if options.includeWarning { result += buckets.warnings }
    return result
}

// MARK: - §2: ExportRow

/// Bundles a book with its enrichment data. Assembled once at the call site,
/// passed into CSV generation. No N+1 queries — data is bulk-fetched before building rows.
struct ExportRow {
    let book: CalibreBook
    let ao3: AO3MetadataRecord?
    let collectionNames: [String]       // all Ambrosia collections (system + user)
    let epubAbsolutePath: String?
}

// MARK: - §3: Filename ID source

enum ExportFilenameIDSource {
    /// Use AO3 work ID when present, fall back to Calibre ID.
    case ao3ThenCalibre
}

// MARK: - ExportManager

/// Exports a list of `CalibreBook` structs to a CSV or copies their EPUBs to a folder.
///
/// CSV rules (RFC 4180 compliant):
/// - First row is the header.
/// - Fields containing commas, double-quotes, or newlines are wrapped in double-quotes.
/// - Internal double-quotes are escaped by doubling: " → ""
/// - Newlines within fields are replaced with a space (keeps rows on one line).
struct ExportManager {

    // MARK: - §2: Enriched CSV

    /// Build the enriched CSV string from an array of `ExportRow` values.
    ///
    /// §2 columns (20 total):
    /// Title, Authors, Series, Tags (§3b filtered),
    /// Word Count (ao3 primary, book fallback), Kudos,
    /// Published Date (ao3 primary, Calibre fallback), Updated Date,
    /// Status (§5: Complete / Work in Progress / Unknown),
    /// Fandoms, Relationships, Characters, Additional Tags, Category,
    /// AO3 Collections, AO3 Series, Story URL, AO3 Work ID,
    /// Collections (all Ambrosia), File Location.
    static func exportToCSV(rows: [ExportRow],
                            tagOptions: TagExportOptions = TagExportOptions()) -> String {
        let header = [
            "Title", "Authors", "Series", "Tags",
            "Word Count", "Kudos",
            "Published Date", "Updated Date",
            "Status",
            "Fandoms", "Relationships", "Characters", "Additional Tags", "Category",
            "AO3 Collections", "AO3 Series", "Story URL", "AO3 Work ID",
            "Collections",
            "File Location"
        ]

        var csvRows: [[String]] = [header]

        for row in rows {
            let tags = filteredTagsForExport(book: row.book, ao3: row.ao3, options: tagOptions)
            csvRows.append([
                row.book.title,
                row.book.authors.joined(separator: "; "),
                row.book.displaySeries ?? "",
                tags.joined(separator: "; "),
                // §2a: ao3 word count is primary; Calibre custom column is fallback.
                (row.ao3?.wordCount ?? row.book.wordCount).map(String.init) ?? "",
                (row.ao3?.kudosCount ?? row.book.kudos).map(String.init) ?? "",
                row.ao3?.publishedDate ?? row.book.publishedDate.map { isoDate($0) } ?? "",
                row.ao3?.updatedDate ?? "",
                completionLabel(row.ao3),                              // §5 naming
                (row.ao3?.fandoms ?? []).joined(separator: "; "),
                (row.ao3?.relationships ?? []).joined(separator: "; "),
                (row.ao3?.characters ?? []).joined(separator: "; "),
                (row.ao3?.additionalTags ?? []).joined(separator: "; "),
                (row.ao3?.categories ?? []).joined(separator: "; "),
                (row.ao3?.ao3Collections ?? []).joined(separator: "; "),
                (row.ao3?.series ?? []).map(\.name).joined(separator: "; "),
                row.ao3?.storyURL ?? "",
                row.ao3?.workID ?? "",
                row.collectionNames.joined(separator: "; "),
                row.epubAbsolutePath ?? ""
            ])
        }

        return csvRows.map { csvRow($0) }.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: - §1: Present CSV export panel (enriched)

    /// Present an NSSavePanel and, if the user confirms, fetch all matching books,
    /// enrich with AO3 metadata and collection membership, then write the CSV.
    ///
    /// - Parameters:
    ///   - currentPageBooks: The currently displayed page (used only as a fallback
    ///     if `session` is unavailable; normally all matching books are fetched via §1).
    ///   - session: The active LibrarySession — used to bulk-fetch AO3 metadata
    ///     and collection membership.
    ///   - filterResult: The active FilterResult, whose calibreIDs drive fetchAllMatchingBooks.
    ///   - toolbarState: Provides sort/ascending and the active filter expression.
    @MainActor
    static func presentExportPanel(books currentPageBooks: [CalibreBook],
                                   session: LibrarySession? = nil,
                                   filterResult: FilterResult? = nil,
                                   toolbarState: LibraryToolbarState? = nil,
                                   tagOptions: TagExportOptions = TagExportOptions()) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Ambrosia Export.csv"
        panel.message = "Choose a location to save the CSV export."
        panel.prompt  = "Export"

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let rows = await buildExportRows(
                    currentPageBooks: currentPageBooks,
                    session: session,
                    filterResult: filterResult,
                    toolbarState: toolbarState
                )
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let csv = exportToCSV(rows: rows, tagOptions: tagOptions)
                        try csv.write(to: url, atomically: true, encoding: .utf8)
                    }.value
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Export Failed"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    await WindowSheetPresenter.presentAlert(alert)
                }
            }
        }
    }

    // MARK: - §1: Build ExportRows (bulk fetch, no N+1)

    /// Which books an export should cover, derived from the active filter result.
    enum ExportScope: Equatable {
        /// No filter result: every book matching the search text.
        case unrestricted
        /// Explicit ID list from a resolved (non-SQL) filter.
        case ids([Int])
        /// SQL-backed filter; the filter expression itself restricts the fetch.
        case sqlFilter
        /// A resolved filter that matched nothing. Nothing to export.
        case empty
    }

    /// For a non-SQL result, an empty `calibreIDs` means zero matches, not
    /// "no restriction" (matches `LibraryRootView.loadPage`).
    static func exportScope(for result: FilterResult?) -> ExportScope {
        guard let result else { return .unrestricted }
        if result.isSQLBacked { return .sqlFilter }
        return result.calibreIDs.isEmpty ? .empty : .ids(result.calibreIDs)
    }

    @MainActor
    static func buildExportRows(currentPageBooks: [CalibreBook],
                                session: LibrarySession?,
                                filterResult: FilterResult?,
                                toolbarState: LibraryToolbarState?) async -> [ExportRow] {
        guard let session, let library = session.library else {
            // Fallback: export current page only, no enrichment
            return currentPageBooks.map { ExportRow(book: $0, ao3: nil, collectionNames: [], epubAbsolutePath: nil) }
        }

        // §1: Fetch all matching books (no pagination), respecting active filter + search.
        let sort = toolbarState?.sortField ?? .title
        let ascending = toolbarState?.ascending ?? true
        let query: SearchQuery
        if let text = toolbarState?.searchText, !text.isEmpty {
            query = SearchQueryParser.parse(text)
        } else {
            query = SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
        }
        // SQL-backed filters (e.g. NOT-tag rules) resolve via the FilterExpression itself,
        // not a pre-resolved ID list — calibreIDs is expected to be empty in that case.
        // An empty explicit-ID result is handled above (`.empty`), not collapsed.
        let scope = exportScope(for: filterResult)
        let restrictIDs: [Int]?
        switch scope {
        case .empty:
            return []
        case .ids(let ids):
            restrictIDs = ids
        case .unrestricted, .sqlFilter:
            restrictIDs = nil
        }
        let activeFilter: FilterExpression? = {
            guard let result = filterResult, result.isSQLBacked else { return nil }
            return toolbarState?.filterExpression
        }()

        var books = await library.fetchAllMatchingBooks(
            ids: restrictIDs,
            query: query,
            filter: activeFilter,
            sort: sort,
            ascending: ascending
        )

        if case .ids = scope {
            // Explicit IDs from FilterResult already respect LibraryVisibilityPolicy.
        } else {
            let policy = LibraryVisibilityPolicy(
                showSkippedCollection: ReaderPreferences.shared.showSkippedCollection,
                shouldGroupSeriesRows: false,
                hideNonAO3PublisherBooks: ReaderPreferences.shared.hideNonAO3PublisherBooks,
                hideAnthologyBooks: ReaderPreferences.shared.hideAnthologyBooks,
                hideDuplicateBooks: ReaderPreferences.shared.hideDuplicateBooks,
                hideBlockedBooks: ReaderPreferences.shared.hideBlockedBooks,
                skippedIDs: session.cachedSkippedIDs,
                seriesOrMergedIDs: session.cachedSeriesOrMergedIDs,
                ao3PublisherIDs: session.cachedAO3PublisherIDs,
                anthologyIDs: session.cachedAnthologyIDs,
                duplicateLoserIDs: session.cachedDuplicateLoserIDs,
                blockedIDs: session.cachedBlockedIDs
            )
            let allowedIDs = Set(policy.filter(books.map(\.id)))
            books = books.filter { allowedIDs.contains($0.id) }
        }

        // §2: Bulk-fetch AO3 metadata and collection membership (not per-book).
        // Sequential awaits on actor-isolated methods; optional-chain async-let
        // has implicit sendability issues in Swift 5.10+.
        let ids = books.map(\.id)
        let ao3Map: [Int: AO3MetadataRecord]
        if let metaDB = session.metaDB {
            ao3Map = (try? await metaDB.ao3Metadata(for: ids)) ?? [:]
        } else {
            ao3Map = [:]
        }
        let membershipByCollectionID: [String: Set<Int>]
        let allCollections: [CollectionRow]
        if let cs = session.collectionStore {
            membershipByCollectionID = (try? await cs.membershipByCollectionID()) ?? [:]
            allCollections = (try? await cs.collections()) ?? []
        } else {
            membershipByCollectionID = [:]
            allCollections = []
        }
        let nameByID = LibraryQueryHelpers.indexed(allCollections.map { ($0.id, $0.name) })

        // Invert: collectionID → Set<calibreID>  ⟹  calibreID → [collectionName]
        // Includes ALL collections (system + user-created) per plan decision.
        var collectionsForBook: [Int: [String]] = [:]
        for (collectionID, memberIDs) in membershipByCollectionID {
            guard let name = nameByID[collectionID] else { continue }
            for calibreID in memberIDs {
                collectionsForBook[calibreID, default: []].append(name)
            }
        }
        // Sort each book's collection list for stable CSV output
        for key in collectionsForBook.keys {
            collectionsForBook[key]?.sort()
        }

        let libraryRoot = library.root

        return books.map { book in
            let ao3 = ao3Map[book.id]
            let epubPath = book.epubURL(libraryRoot: libraryRoot)?.path
            let collections = collectionsForBook[book.id] ?? []
            return ExportRow(book: book, ao3: ao3, collectionNames: collections,
                             epubAbsolutePath: epubPath)
        }
    }

    // MARK: - §3: EPUB folder export (async, with progress)

    /// Copy EPUBs to `destination` and call `progress` after each file.
    /// Returns (copied, skippedTitles) when done. `copied` counts distinct books
    /// successfully copied at least once, not the total number of file-copy
    /// operations — a multi-series book copied into three series folders still
    /// counts as one toward `copied`.
    /// Options for `exportEPUBs`, grouped to keep the function's parameter
    /// count within lint limits. `destination`/`ao3Map`/`groupBySeries` are
    /// required per call; `seriesEntries`/`filenameIDSource` default like
    /// their prior standalone-parameter defaults did.
    struct ExportEPUBsOptions {
        var destination: URL
        var ao3Map: [Int: AO3MetadataRecord]
        var groupBySeries: Bool
        var seriesEntries: [Int: [SeriesCacheEntry]] = [:]
        var filenameIDSource: ExportFilenameIDSource = .ao3ThenCalibre
        var overwriteExisting: Bool = true
    }

    final class DestinationPlanner: @unchecked Sendable {
        private let lock = NSLock()
        private var reservedPaths = Set<String>()

        func uniqueDestination(for filename: String, in directory: URL, allowOverwriteExisting: Bool = false) -> URL {
            lock.lock()
            defer { lock.unlock() }
            let ext  = (filename as NSString).pathExtension
            let stem = (filename as NSString).deletingPathExtension
            var candidate = directory.appendingPathComponent(filename)
            var suffix = 2
            while (!allowOverwriteExisting && FileManager.default.fileExists(atPath: candidate.path))
                || reservedPaths.contains(candidate.path) {
                let newName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                candidate = directory.appendingPathComponent(newName)
                suffix += 1
            }
            reservedPaths.insert(candidate.path)
            return candidate
        }
    }

    static func exportEPUBs(
        books: [CalibreBook],
        libraryRoot: URL,
        options: ExportEPUBsOptions,
        progress: @Sendable @escaping (Int) -> Void
    ) async -> (copied: Int, skipped: [String]) {
        let destination = options.destination
        let ao3Map = options.ao3Map
        let groupBySeries = options.groupBySeries
        let seriesEntries = options.seriesEntries
        let filenameIDSource = options.filenameIDSource
        let planner = DestinationPlanner()

        return await Task.detached(priority: .userInitiated) {
            let startTime = CFAbsoluteTimeGetCurrent()
            var copied = 0
            var skipped: [String] = []
            let totalBooks = books.count
            guard totalBooks > 0 else { return (0, []) }

            let maxConcurrent = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
            let destPath = destination.path
            let logMsg = "Starting direct EPUB export: \(totalBooks) books to '\(destPath)' " +
                "(overwrite: \(options.overwriteExisting), concurrency: \(maxConcurrent))"
            exportLogger.info("\(logMsg)")

            if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: destination.path),
               let freeBytes = attributes[.systemFreeSize] as? Int64 {
                let freeMB = freeBytes / (1024 * 1024)
                exportLogger.info("Destination volume free space: \(freeMB) MB")
                if freeMB < 500 {
                    exportLogger.warning("Low disk space warning: destination volume has only \(freeMB) MB free")
                }
            }

            func processSingleBook(_ book: CalibreBook) -> (copied: Bool, title: String) {
                autoreleasepool {
                    exportLogger.debug("Starting export for [\(book.id)] '\(book.displayTitle)'")
                    guard let source = book.epubURL(libraryRoot: libraryRoot) else {
                        exportLogger.warning("Book ID \(book.id) ('\(book.displayTitle)') has no EPUB file at library root")
                        return (false, book.displayTitle)
                    }
                    let targetFolders: [(url: URL, seriesIndex: Int?, seriesName: String?)]
                    if groupBySeries, let entries = seriesEntries[book.id], !entries.isEmpty {
                        var seenFolderNames = Set<String>()
                        targetFolders = entries.compactMap { entry -> (URL, Int?, String?)? in
                            let sanitizedName = CalibreBook.sanitizedForFilename(entry.seriesName)
                            let rawIDSuffix = entry.ao3SeriesID ?? entry.calibreSeriesID.map(String.init) ?? ""
                            let idSuffix = rawIDSuffix.isEmpty ? "" : CalibreBook.sanitizedForFilename(rawIDSuffix)
                            let folderName = idSuffix.isEmpty ? sanitizedName : "\(sanitizedName)-\(idSuffix)"
                            guard seenFolderNames.insert(folderName).inserted else { return nil }
                            return (destination.appendingPathComponent(folderName), entry.seriesIndex, entry.seriesName)
                        }
                    } else {
                        targetFolders = [(destination, nil, nil)]
                    }

                    var copiedThisBook = false
                    for targetFolder in targetFolders {
                        let filename = book.exportFilename(
                            ao3: ao3Map[book.id],
                            idSource: filenameIDSource,
                            seriesIndexPrefix: targetFolder.seriesIndex
                        )
                        try? FileManager.default.createDirectory(at: targetFolder.url, withIntermediateDirectories: true)
                        let dest = planner.uniqueDestination(
                            for: filename,
                            in: targetFolder.url,
                            allowOverwriteExisting: options.overwriteExisting
                        )

                        let isSameFile = (source.standardizedFileURL.path == dest.standardizedFileURL.path)
                        if isSameFile {
                            copiedThisBook = true
                            continue
                        }

                        let fm = FileManager.default
                        let stagingURL = targetFolder.url.appendingPathComponent(".\(dest.lastPathComponent).tmp-\(UUID().uuidString)")
                        do {
                            try fm.copyItem(at: source, to: stagingURL)
                            if options.overwriteExisting && fm.fileExists(atPath: dest.path) {
                                _ = try fm.replaceItemAt(dest, withItemAt: stagingURL)
                            } else {
                                try fm.moveItem(at: stagingURL, to: dest)
                            }
                            copiedThisBook = true
                        } catch let copyErr {
                            try? fm.removeItem(at: stagingURL)
                            exportLogger.error("Direct copy failed for book ID \(book.id) to '\(dest.path)': \(copyErr.localizedDescription)")
                        }
                    }
                    exportLogger.debug("Finished export for [\(book.id)] '\(book.displayTitle)' (copied: \(copiedThisBook))")
                    return (copiedThisBook, book.displayTitle)
                }
            }

            var iterator = books.makeIterator()
            var processedCount = 0

            await withTaskGroup(of: (Bool, String).self) { group in
                for _ in 0..<maxConcurrent {
                    if let nextBook = iterator.next() {
                        group.addTask { processSingleBook(nextBook) }
                    }
                }

                while let result = await group.next() {
                    processedCount += 1
                    if result.0 {
                        copied += 1
                    } else {
                        skipped.append(result.1)
                    }

                    // Responsive UI progress callbacks
                    if processedCount == 1 || processedCount % 5 == 0 || processedCount == totalBooks {
                        progress(processedCount)
                    }

                    if processedCount == 1 || processedCount % 25 == 0 || processedCount == totalBooks {
                        exportLogger.info("Export progress: \(processedCount)/\(totalBooks) (\(copied) copied, \(skipped.count) skipped)")
                    }

                    if let nextBook = iterator.next() {
                        group.addTask { processSingleBook(nextBook) }
                    }
                }
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let durationStr = String(format: "%.2f", elapsed)
            exportLogger.info("EPUB export finished in \(durationStr)s: \(copied) copied, \(skipped.count) skipped of \(totalBooks)")
            return (copied, skipped)
        }.value
    }

    /// Exports at or above this count trigger a confirmation alert before any
    /// file I/O begins, since the folder-choice moment is the last point the
    /// user can cheaply back out before the copy loop runs to completion.
    static let largeExportThreshold = 1000

    /// Present a folder picker and copy all matching EPUBs into the chosen directory.
    /// Files are renamed using exportFilename() (§3). Collisions are resolved with -2, -3, …
    /// Delegates to `exportEPUBs` for the actual copy logic so the series-duplication
    /// behavior (a multi-series book copied into every one of its series' folders)
    /// only needs to be implemented and tested in one place.
    @MainActor
    static func presentEPUBExportPanel(books: [CalibreBook],
                                       libraryRoot: URL,
                                       ao3Map: [Int: AO3MetadataRecord],
                                       groupBySeries: Bool = false,
                                       seriesEntries: [Int: [SeriesCacheEntry]] = [:],
                                       filenameIDSource: ExportFilenameIDSource = .ao3ThenCalibre) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        panel.message = "Choose a folder to copy \(books.count) EPUB\(books.count == 1 ? "" : "s") into."

        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }

            Task { @MainActor in
                if books.count >= largeExportThreshold {
                    let confirm = NSAlert()
                    confirm.messageText = "Export \(books.count) EPUBs?"
                    confirm.informativeText = "This will copy \(books.count) files to \"\(destination.lastPathComponent)\" and may take a while."
                    confirm.addButton(withTitle: "Export")
                    confirm.addButton(withTitle: "Cancel")
                    confirm.alertStyle = .warning
                    guard await WindowSheetPresenter.presentAlert(confirm) == .alertFirstButtonReturn else { return }
                }

                let (copied, skipped) = await exportEPUBs(
                    books: books,
                    libraryRoot: libraryRoot,
                    options: ExportEPUBsOptions(
                        destination: destination,
                        ao3Map: ao3Map,
                        groupBySeries: groupBySeries,
                        seriesEntries: seriesEntries,
                        filenameIDSource: filenameIDSource
                    ),
                    progress: { _ in }
                )
                presentEPUBExportSummary(copied: copied, skipped: skipped)
            }
        }
    }

    /// §3: Unique destination — appends -2, -3, … to the stem to avoid overwriting.
    static func uniqueDestination(for filename: String, in directory: URL) -> URL {
        let ext  = (filename as NSString).pathExtension
        let stem = (filename as NSString).deletingPathExtension
        var candidate = directory.appendingPathComponent(filename)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            candidate = directory.appendingPathComponent(newName)
            suffix += 1
        }
        return candidate
    }

    @MainActor
    static func presentEPUBExportSummary(copied: Int, skipped: [String], on window: NSWindow? = nil) {
        let alert = NSAlert()
        if skipped.isEmpty {
            alert.messageText = "Export Complete"
            alert.informativeText = "Copied \(copied) EPUB\(copied == 1 ? "" : "s")."
            alert.alertStyle = .informational
        } else {
            alert.messageText = "Export Finished with Warnings"
            let skippedList = skipped.prefix(10).joined(separator: "\n")
            let more = skipped.count > 10 ? "\n… and \(skipped.count - 10) more." : ""
            alert.informativeText = "Copied \(copied) EPUB\(copied == 1 ? "" : "s").\n\nCould not copy:\n\(skippedList)\(more)"
            alert.alertStyle = .warning
        }
        alert.addButton(withTitle: "OK")

        WindowSheetPresenter.presentAlert(alert, for: window)
    }

    // MARK: - Helpers

    private static let isoDateFormatterLock = OSAllocatedUnfairLock<DateFormatter>(initialState: {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }())

    /// ISO date string for a Date value (yyyy-MM-dd).
    /// Internal (not private): reused by AnnotationExportManager.
    static func isoDate(_ date: Date) -> String {
        isoDateFormatterLock.withLock { $0.string(from: date) }
    }

    /// §5: Map AO3 completion state to a human-readable string using the new case names.
    private static func completionLabel(_ ao3: AO3MetadataRecord?) -> String {
        guard let ao3 else { return "Unknown" }
        if ao3.isComplete { return AO3CompletionStatus.complete.rawValue }
        return AO3CompletionStatus.workInProgress.rawValue
    }

    /// Encode a single CSV row. Each field is escaped individually.
    /// Internal (not private): reused by AnnotationExportManager so both
    /// CSV writers share one RFC 4180 escaping implementation.
    static func csvRow(_ fields: [String]) -> String {
        fields.map { csvEscape($0) }.joined(separator: ",")
    }

    /// Escape a single field per RFC 4180.
    static func csvEscape(_ field: String) -> String {
        var sanitised = field
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let trimmedStart = sanitised.drop(while: { $0 == " " })
        if let first = trimmedStart.first,
           first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" {
            sanitised = "'" + sanitised
        }
        let needsQuoting = sanitised.contains(",") || sanitised.contains("\"")
        if needsQuoting {
            let escaped = sanitised.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return sanitised
    }
}

// MARK: - §3: CalibreBook filename helpers

extension CalibreBook {

    /// §3: Produce a filesystem-safe EPUB filename.
    /// Format: "<index-prefix><sanitised-title>-<id>.epub"
    /// ID: AO3 work ID when available; Calibre ID as fallback.
    /// `seriesIndexPrefix`, when present, is zero-padded to 2 digits and
    /// prepended (e.g. "01 - Title-12345.epub") — used only within
    /// series-grouped export folders (bug #3); ungrouped/single-book export
    /// passes `nil` and is unaffected.
    func exportFilename(ao3: AO3MetadataRecord?,
                        idSource: ExportFilenameIDSource = .ao3ThenCalibre,
                        seriesIndexPrefix: Int? = nil) -> String {
        let base = Self.sanitizedForFilename(displayTitle)
        let rawWorkID = ao3?.workID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitizedWorkID = rawWorkID.flatMap { raw -> String? in
            guard !raw.isEmpty else { return nil }
            let clean = Self.sanitizedForFilename(raw)
            return clean == "Untitled" ? nil : clean
        }
        let suffix = sanitizedWorkID ?? String(id)
        let prefix = seriesIndexPrefix.map { String(format: "%02d - ", $0) } ?? ""
        return "\(prefix)\(base)-\(suffix).epub"
    }

    /// Strip characters that are illegal or problematic in macOS filenames.
    /// Truncates to 120 characters to stay well under HFS+ limits and guards
    /// against empty names or dot-only traversal segments (`.`, `..`).
    static func sanitizedForFilename(_ raw: String) -> String {
        // Characters forbidden in macOS filenames (HFS+): / and NUL.
        // We also strip characters that cause problems cross-platform or in shells.
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>\0")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Collapse runs of whitespace
        let collapsed = cleaned.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let truncated = String(collapsed.prefix(120))
        if truncated.isEmpty || truncated.allSatisfy({ $0 == "." }) {
            return "Untitled"
        }
        return truncated
    }
}
