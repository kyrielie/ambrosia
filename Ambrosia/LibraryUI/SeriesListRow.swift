import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SeriesRowDisplayModel: Equatable, Sendable {
    let stats: LibraryStats
    let cappedPills: [TagPillDisplay]
    let hiddenPillCount: Int
    let hiddenPillsTooltip: String
    let description: RowDescriptionContent

    @MainActor
    static func build(
        series: SeriesGroup,
        hideFanworksTagPill: Bool,
        formatDate: (Date) -> String
    ) -> SeriesRowDisplayModel {
        let pills = TagPillDisplay.makeForSeries(
            TagPillDisplay.SeriesTagFacets(
                fandoms: series.allFandoms,
                relationships: series.allRelationships,
                characters: series.allCharacters,
                categories: series.allCategories,
                warnings: series.allWarnings,
                ratings: series.allRatings,
                additionalTags: series.allAdditionalTags,
                tags: series.allTags
            ),
            hideFanworks: hideFanworksTagPill
        )
        let capped = TagPillDisplay.capped(pills, max: TagPillDisplay.maxVisibleSeries)
        let tooltip = capped.hiddenCount > 0
            ? pills.dropFirst(capped.shown.count).map(\.label).joined(separator: ", ")
            : ""
        let stats = Self.makeStats(series: series, formatDate: formatDate)
        let description = RowDescriptionContent.series(works: series.works)
        return SeriesRowDisplayModel(
            stats: stats,
            cappedPills: capped.shown,
            hiddenPillCount: capped.hiddenCount,
            hiddenPillsTooltip: tooltip,
            description: description
        )
    }

    static func makeStats(series: SeriesGroup, formatDate: (Date) -> String) -> LibraryStats {
        LibraryStats(
            chapterText: series.displayChapterCount.nilIfEmpty,
            isComplete: series.isComplete,
            wordText: series.displayWordCount.nilIfEmpty,
            publishedText: series.earliestPublished.map(formatDate),
            updatedText: series.latestUpdated.map(formatDate)
        )
    }
}

struct SeriesListRow: View, Equatable {
    let series: SeriesGroup
    let hideFanworksTagPill: Bool
    let likeState: SeriesLikeState
    let onTagTap: (String, FilterField) -> Void
    var onTagExclude: ((String, FilterField) -> Void)?
    var onTagBlock: ((String, FilterField) -> Void)?
    let onLikeToggle: () -> Void
    let onOpen: () -> Void
    let readLaterState: SeriesLikeState
    let onReadLaterToggle: () -> Void
    let onSkip: () -> Void
    let onMarkRead: () -> Void
    let onResetProgress: () -> Void
    let onCollectionChanged: () -> Void
    let activeCollectionID: String?
    let onRemoveFromCollection: (String) -> Void
    let isSelected: Bool
    let displayModel: SeriesRowDisplayModel
    var onShowIndex: (() -> Void)?
    var onShowFullDescription: ((RowDescriptionContent) -> Void)?
    var onShowCollectionPicker: (() -> Void)?
    var includeContextMenu: Bool = true
    var secondaryTextColor: Color = .secondary
    var likedColor: Color = ThemePaletteStore.shared.likedColor
    var readLaterColor: Color = ThemePaletteStore.shared.readLaterColor
    var summaryLineLimit: Int = 10
    var maxVisibleTags: Int = 30
    var showRowStats: Bool = true

    @State private var showIndex = false
    @State private var showCollectionPicker = false
    @State private var optimisticLikeState: SeriesLikeState?
    @State private var optimisticReadLaterState: SeriesLikeState?

    private var effectiveLikeState: SeriesLikeState { optimisticLikeState ?? likeState }
    private var effectiveReadLaterState: SeriesLikeState { optimisticReadLaterState ?? readLaterState }

    // Closures are excluded (functions aren't Equatable); everything that
    // actually varies the rendered content is included. Mirrors BookListRow's
    // `==`, and — unlike the version that shipped without this — must be kept
    // in sync with every stored property added above.
    static func == (lhs: SeriesListRow, rhs: SeriesListRow) -> Bool {
        lhs.series               == rhs.series
            && lhs.hideFanworksTagPill == rhs.hideFanworksTagPill
            && lhs.likeState           == rhs.likeState
            && lhs.readLaterState      == rhs.readLaterState
            && lhs.activeCollectionID  == rhs.activeCollectionID
            && lhs.isSelected          == rhs.isSelected
            && lhs.secondaryTextColor  == rhs.secondaryTextColor
            && lhs.likedColor          == rhs.likedColor
            && lhs.readLaterColor      == rhs.readLaterColor
            && lhs.summaryLineLimit    == rhs.summaryLineLimit
            && lhs.maxVisibleTags      == rhs.maxVisibleTags
            && lhs.showRowStats        == rhs.showRowStats
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RowTitleButton(text: series.seriesName, font: .headline.weight(.semibold),
                               lineLimit: 2, help: "Open series", action: onOpen)
                Text("\(series.works.count) works")
                    .font(.caption)
                    .foregroundStyle(secondaryTextColor)
                if !series.indexRangeText.isEmpty {
                    Text(series.indexRangeText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(series.missingIndices.isEmpty ? secondaryTextColor : Color.orange)
                }
                Spacer()
                if onShowIndex == nil {
                    Button {
                        showIndex.toggle()
                    } label: {
                        Image(systemName: series.missingIndices.isEmpty ? "list.number" : "exclamationmark.triangle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(series.missingIndices.isEmpty ? "Show series index" : "Missing works")
                    .accessibilityLabel(series.missingIndices.isEmpty ? "Show series index" : "Missing works")
                    .popover(isPresented: $showIndex) { SeriesIndexPopoverView(series: series) }
                } else {
                    Button {
                        onShowIndex?()
                    } label: {
                        Image(systemName: series.missingIndices.isEmpty ? "list.number" : "exclamationmark.triangle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(series.missingIndices.isEmpty ? "Show series index" : "Missing works")
                    .accessibilityLabel(series.missingIndices.isEmpty ? "Show series index" : "Missing works")
                }
                Button {
                    optimisticLikeState = effectiveLikeState == .full ? .none : .full
                    onLikeToggle()
                } label: {
                    Image(systemName: effectiveLikeState == .none ? "heart" : "heart.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(
                            effectiveLikeState == .full
                                ? likedColor
                                : (effectiveLikeState == .partial ? likedColor.opacity(0.55) : Color.secondary)
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!series.isFlaggable)
                .help(effectiveLikeState == .full ? "Unlike Series" : "Like Series")
                .accessibilityLabel(effectiveLikeState == .full ? "Unlike Series" : "Like Series")
                Button {
                    optimisticReadLaterState = effectiveReadLaterState == .full ? .none : .full
                    onReadLaterToggle()
                } label: {
                    Image(systemName: effectiveReadLaterState == .none ? "bookmark" : "bookmark.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(
                            effectiveReadLaterState == .full
                                ? readLaterColor
                                : (effectiveReadLaterState == .partial ? readLaterColor.opacity(0.55) : Color.secondary)
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!series.isFlaggable)
                .help(effectiveReadLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later")
                .accessibilityLabel(effectiveReadLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later")
            }
            Text(series.displayAuthors)
                .font(.subheadline)
                .foregroundStyle(secondaryTextColor)
                .lineLimit(1)
            if showRowStats {
                LibraryStatsRow(stats: displayModel.stats, secondaryTextColor: secondaryTextColor)
            }
            tagsRow
            if summaryLineLimit > 0, !displayModel.description.sections.isEmpty {
                RowDescriptionPreview(
                    content: displayModel.description,
                    lineLimit: summaryLineLimit,
                    textColor: secondaryTextColor,
                    onShowFullDescription: onShowFullDescription
                )
            }
        }
        // Outside a List the row no longer stretches to the row width, so
        // extend the frame to keep the double-click hit area full width.
        .frame(maxWidth: .infinity, alignment: .leading)
        // Row-open double-click lives on a layer behind the content, so
        // buttons, pills and popover triggers never see it.
        .background {
            if includeContextMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: onOpen)
            }
        }
        .onChange(of: series.id) { _, _ in
            optimisticLikeState = nil
            optimisticReadLaterState = nil
        }
        .onChange(of: likeState) { _, newState in
            optimisticLikeState = newState
        }
        .onChange(of: readLaterState) { _, newState in
            optimisticReadLaterState = newState
        }

        if includeContextMenu {
            content
                .contextMenu {
                    Button("Open Series", action: onOpen)
                    Button("Show Individual Works") {
                        if let onShowIndex {
                            onShowIndex()
                        } else {
                            showIndex = true
                        }
                    }
                    Button("Reveal in Finder") {
                        AppDelegate.shared?.revealInFinder(books: series.works)
                    }
                    Divider()
                    Button(effectiveLikeState == .full ? "Unlike Series" : "Like Series") {
                        optimisticLikeState = effectiveLikeState == .full ? .none : .full
                        onLikeToggle()
                    }
                        .disabled(!series.isFlaggable)
                    Button(effectiveReadLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later") {
                        optimisticReadLaterState = effectiveReadLaterState == .full ? .none : .full
                        onReadLaterToggle()
                    }
                        .disabled(!series.isFlaggable)
                    Button("Mark Series as Read", action: onMarkRead)
                    Button("Reset Series Reading Progress", action: onResetProgress)
                    Button("Skip Series", action: onSkip)
                    Divider()
                    Button("Add to Collection…") {
                        if let onShowCollectionPicker {
                            onShowCollectionPicker()
                        } else {
                            showCollectionPicker = true
                        }
                    }
                    if let activeCollectionID {
                        Button("Remove from Collection") { onRemoveFromCollection(activeCollectionID) }
                    }
                    Divider()
                    Button("Export Missing Works Manifest…") {
                        exportSeriesManifest()
                    }
                    Button("Export Series as Omnibus EPUB 3…") {
                        exportSeriesOmnibus()
                    }
                }
                .popover(isPresented: $showCollectionPicker, arrowEdge: .trailing) {
                    CollectionSearchPickerView(
                        calibreIDs: series.works.map(\.id),
                        onChange: { onCollectionChanged() },
                        onComplete: { showCollectionPicker = false }
                    )
                }
        } else {
            content
        }
    }

    @ViewBuilder
    private var tagsRow: some View {
        if maxVisibleTags > 0, !displayModel.cappedPills.isEmpty {
            let sliced = TagPillDisplay.capped(displayModel.cappedPills, max: maxVisibleTags)
            let totalHidden = sliced.hiddenCount + displayModel.hiddenPillCount
            let overflowTooltip: String = {
                let extraNames = displayModel.cappedPills.dropFirst(sliced.shown.count).map(\.label)
                if extraNames.isEmpty { return displayModel.hiddenPillsTooltip }
                if displayModel.hiddenPillsTooltip.isEmpty { return extraNames.joined(separator: ", ") }
                return (extraNames + [displayModel.hiddenPillsTooltip]).joined(separator: ", ")
            }()
            FlowLayout(spacing: 4) {
                ForEach(sliced.shown) { pill in
                    Button {
                        guard RowClickPolicy.shouldHandleCurrentClick else { return }
                        onTagTap(pill.label, pill.field)
                    } label: {
                        tagPill(pill.label, role: pill.role, isSelected: isSelected)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Filter by \(pill.label)")
                    .contextMenu {
                        Button("Filter by \(pill.label)") {
                            onTagTap(pill.label, pill.field)
                        }
                        if let onTagExclude {
                            Button("Exclude \(pill.label)") {
                                onTagExclude(pill.label, pill.field)
                            }
                        }
                        if let onTagBlock {
                            Divider()
                            Button("Blacklist \(pill.label)", role: .destructive) {
                                onTagBlock(pill.label, pill.field)
                            }
                        }
                        Divider()
                        Button("Copy Tag") {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(pill.label, forType: .string)
                        }
                    }
                }
                if totalHidden > 0 {
                    tagPill("+\(totalHidden)", role: .freeform, isSelected: isSelected)
                        .help(overflowTooltip)
                }
            }
        }
    }

    @MainActor
    private static let ymdFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    @MainActor
    static func formatDate(_ date: Date) -> String {
        ymdFormatter.string(from: date)
    }

    private func tagPill(_ label: String, role: AO3TagRole, isSelected: Bool) -> some View {
        AO3TagPill(label: label, role: role, isSelected: isSelected)
    }

    private var indexPopover: some View {
        SeriesIndexPopoverView(series: series)
    }

    private func exportSeriesManifest() {
        Self.exportManifest(for: series)
    }

    @MainActor
    static func exportManifest(for series: SeriesGroup) {
        Task { @MainActor in
            let workIDs = series.works.map(\.id)
            let metaByID = (try? await AppDelegate.shared?.session.metaDB?.ao3Metadata(for: workIDs)) ?? [:]
            let report = SeriesGapAnalyzer.analyze(series: series, metadataByID: metaByID)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText, .html]
            let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
            let safeName = series.seriesName.components(separatedBy: invalid).joined(separator: "_")
            panel.nameFieldStringValue = "\(safeName)_manifest.txt"
            panel.message = "Choose a location to save the missing works download manifest."
            panel.prompt = "Export"

            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                let content: String
                if url.pathExtension.lowercased() == "html" {
                    content = SeriesGapManifestBuilder.generateHTMLManifest(report: report)
                } else {
                    content = SeriesGapManifestBuilder.generateTextManifest(report: report)
                }
                do {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Failed to Save Manifest"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    WindowSheetPresenter.presentAlert(alert)
                }
            }
        }
    }

    private func exportSeriesOmnibus() {
        Self.exportOmnibus(for: series)
    }

    @MainActor
    static func exportOmnibus(for series: SeriesGroup) {
        guard let session = AppDelegate.shared?.session,
              let libraryRoot = session.activeURL else { return }

        let panel = NSSavePanel()
        if let epubType = UTType(filenameExtension: "epub") {
            panel.allowedContentTypes = [epubType]
        }
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
        let safeName = series.seriesName.components(separatedBy: invalid).joined(separator: "_")
        panel.nameFieldStringValue = "\(safeName) (Omnibus).epub"
        panel.message = "Choose a destination for the EPUB 3 Series Omnibus."
        panel.prompt = "Export Omnibus"

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let seriesSnapshot = series
            Task {
                var metaByID: [Int: AO3MetadataRecord] = [:]
                if let metaDB = session.metaDB {
                    metaByID = (try? await metaDB.ao3Metadata(for: seriesSnapshot.works.map(\.id))) ?? [:]
                }
                do {
                    let metaSnapshot = metaByID
                    try await Task.detached(priority: .userInitiated) {
                        try AO3OmnibusBuilder.buildOmnibus(
                            series: seriesSnapshot,
                            libraryRoot: libraryRoot,
                            metadataByID: metaSnapshot,
                            incompletePolicy: .includeWithPlaceholders,
                            unfinishedPolicy: .tagAsWIP,
                            destinationEPUB: url
                        )
                    }.value
                } catch {
                    await MainActor.run {
                        let alert = NSAlert()
                        alert.messageText = "Omnibus Export Failed"
                        alert.informativeText = error.localizedDescription
                        alert.alertStyle = .warning
                        WindowSheetPresenter.presentAlert(alert)
                    }
                }
            }
        }
    }
}

struct SeriesIndexPopoverView: View {
    let series: SeriesGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(series.seriesName).font(.headline)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(series.works, id: \.id) { work in
                        HStack {
                            Text("\(series.displayIndex(for: work) ?? 0).")
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .trailing)
                            Text(work.displayTitle).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxHeight: 360)

            if !series.missingIndices.isEmpty {
                Divider()
                Text("Missing: \(series.missingIndices.map(String.init).joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .frame(width: 340)
        .frame(maxHeight: 460)
    }
}

struct SingletonSeriesWarningButton: View {
    let warnings: [SingletonSeriesWarning]
    @State private var showIndex = false

    private var helpText: String {
        warnings.count == 1
            ? warnings[0].displayText
            : "\(warnings.count) orphaned series memberships"
    }

    var body: some View {
        Button {
            showIndex.toggle()
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .buttonStyle(.borderless)
        .help(helpText)
        .popover(isPresented: $showIndex) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(warnings.enumerated()), id: \.offset) { offset, warning in
                    if offset > 0 { Divider() }
                    Text(warning.seriesName).font(.headline)
                    Text("Local index: #\(warning.seriesIndex)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("\(warning.seriesIndex).")
                            .foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .trailing)
                        Text(warning.title).lineLimit(1)
                    }
                    Text(warning.displayText)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(14)
            .frame(width: 340)
        }
    }
}
