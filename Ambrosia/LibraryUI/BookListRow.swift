import AmbrosiaShared
import SwiftUI
import AppKit

/// Row title as a link-style button: single click opens the work. Shows a
/// pointing-hand cursor so it reads as clickable without per-row tracking areas.
struct RowTitleButton: View {
    let text: String
    let font: Font
    let lineLimit: Int
    let help: String
    let action: () -> Void

    var body: some View {
        Button {
            guard RowClickPolicy.shouldHandleCurrentClick else { return }
            action()
        } label: {
            Text(text)
                .font(font)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(help)
    }
}

// MARK: - Book list row

struct BookListRow: View, Equatable {
    let book: CalibreBook
    let bookState: BookState?
    let ao3Metadata: AO3MetadataRecord?
    let ao3ExtractionDiagnostic: AO3ExtractionDiagnostic?
    let singletonSeriesWarnings: [SingletonSeriesWarning]
    let isLiked: Bool
    let isInReadLater: Bool
    let onReadLaterToggle: () -> Void
    let hideFanworksTagPill: Bool
    let correctCalibreAmpEntities: Bool
    let searchBadge: SearchMatchBadge?
    let onTagTap: (String, FilterField) -> Void
    var onTagExclude: ((String, FilterField) -> Void)?
    var onTagBlock: ((String, FilterField) -> Void)?
    let onAuthorTap: (String) -> Void
    let onOpen: () -> Void
    let onLikeToggle: () -> Void
    let onSkip: () -> Void
    let onMarkRead: () -> Void
    let onResetProgress: () -> Void
    let onCollectionChanged: () -> Void
    let activeCollectionID: String?
    let onRemoveFromCollection: (String) -> Void
    let displayModel: BookRowDisplayModel
    let onShowFullDescription: ((RowDescriptionContent) -> Void)?
    let onShowCollectionPicker: (() -> Void)?
    let includeContextMenu: Bool
    let secondaryTextColor: Color
    let accentColor: Color
    let likedColor: Color
    let readLaterColor: Color
    let isLastOpened: Bool
    let summaryLineLimit: Int
    let maxVisibleTags: Int
    let showRowStats: Bool
    let tagPillStyle: AO3TagPillStyle?
    @State private var optimisticLiked: Bool?
    @State private var optimisticReadLater: Bool?
    @State private var showCollectionPicker = false
    @State private var tagPillHitMap = TagPillHitMap()

    private var effectiveLiked: Bool { optimisticLiked ?? isLiked }
    private var effectiveReadLater: Bool { optimisticReadLater ?? isInReadLater }

    nonisolated static func == (lhs: BookListRow, rhs: BookListRow) -> Bool {
        lhs.book.id                       == rhs.book.id
            && lhs.book.title             == rhs.book.title
            && lhs.book.series            == rhs.book.series
            && lhs.book.seriesIndex       == rhs.book.seriesIndex
            && lhs.book.wordCount         == rhs.book.wordCount
            && lhs.book.kudos             == rhs.book.kudos
            && lhs.book.authors           == rhs.book.authors
            && lhs.book.tags              == rhs.book.tags
            && lhs.book.comment           == rhs.book.comment
            && lhs.ao3Metadata            == rhs.ao3Metadata
            && lhs.ao3ExtractionDiagnostic == rhs.ao3ExtractionDiagnostic
            && lhs.singletonSeriesWarnings == rhs.singletonSeriesWarnings
            && lhs.bookState?.calibreID        == rhs.bookState?.calibreID
            && lhs.isLiked                     == rhs.isLiked
            && lhs.isInReadLater                == rhs.isInReadLater
            && lhs.hideFanworksTagPill         == rhs.hideFanworksTagPill
            && lhs.correctCalibreAmpEntities   == rhs.correctCalibreAmpEntities
            && lhs.searchBadge                 == rhs.searchBadge
            && lhs.bookState?.totalReadPercent == rhs.bookState?.totalReadPercent
            && lhs.activeCollectionID          == rhs.activeCollectionID
            && lhs.secondaryTextColor          == rhs.secondaryTextColor
            && lhs.accentColor                 == rhs.accentColor
            && lhs.likedColor                  == rhs.likedColor
            && lhs.readLaterColor              == rhs.readLaterColor
            && lhs.isLastOpened                == rhs.isLastOpened
            && lhs.summaryLineLimit            == rhs.summaryLineLimit
            && lhs.maxVisibleTags              == rhs.maxVisibleTags
            && lhs.showRowStats                == rhs.showRowStats
            && lhs.tagPillStyle                == rhs.tagPillStyle
    }

    init(book: CalibreBook,
         bookState: BookState?,
         ao3Metadata: AO3MetadataRecord?,
         ao3ExtractionDiagnostic: AO3ExtractionDiagnostic?,
         singletonSeriesWarnings: [SingletonSeriesWarning],
         isLiked: Bool,
         hideFanworksTagPill: Bool,
         correctCalibreAmpEntities: Bool,
         searchBadge: SearchMatchBadge? = nil,
         onTagTap: @escaping (String, FilterField) -> Void,
         onTagExclude: ((String, FilterField) -> Void)? = nil,
         onTagBlock: ((String, FilterField) -> Void)? = nil,
         onAuthorTap: @escaping (String) -> Void,
         onOpen: @escaping () -> Void,
         isInReadLater: Bool,
         onReadLaterToggle: @escaping () -> Void,
         onLikeToggle: @escaping () -> Void,
         onSkip: @escaping () -> Void,
         onMarkRead: @escaping () -> Void,
         onResetProgress: @escaping () -> Void,
         onCollectionChanged: @escaping () -> Void,
         activeCollectionID: String?,
         onRemoveFromCollection: @escaping (String) -> Void,
         displayModel: BookRowDisplayModel? = nil,
         onShowFullDescription: ((RowDescriptionContent) -> Void)? = nil,
         onShowCollectionPicker: (() -> Void)? = nil,
         includeContextMenu: Bool = true,
         secondaryTextColor: Color = .secondary,
         accentColor: Color = .accentColor,
         likedColor: Color? = nil,
         readLaterColor: Color? = nil,
         isLastOpened: Bool = false,
         summaryLineLimit: Int = 10,
         maxVisibleTags: Int = 30,
         showRowStats: Bool = true,
         tagPillStyle: AO3TagPillStyle? = nil) {
        self.book         = book
        self.bookState    = bookState
        self.ao3Metadata  = ao3Metadata
        self.ao3ExtractionDiagnostic = ao3ExtractionDiagnostic
        self.singletonSeriesWarnings = singletonSeriesWarnings
        self.isLiked      = isLiked
        self.isInReadLater = isInReadLater
        self.onReadLaterToggle = onReadLaterToggle
        self.hideFanworksTagPill = hideFanworksTagPill
        self.correctCalibreAmpEntities = correctCalibreAmpEntities
        self.searchBadge = searchBadge
        self.onTagTap       = onTagTap
        self.onTagExclude   = onTagExclude
        self.onTagBlock     = onTagBlock
        self.onAuthorTap    = onAuthorTap
        self.onOpen = onOpen
        self.onLikeToggle = onLikeToggle
        self.onSkip       = onSkip
        self.onMarkRead   = onMarkRead
        self.onResetProgress = onResetProgress
        self.onCollectionChanged = onCollectionChanged
        self.activeCollectionID = activeCollectionID
        self.onRemoveFromCollection = onRemoveFromCollection
        self.onShowFullDescription = onShowFullDescription
        self.onShowCollectionPicker = onShowCollectionPicker
        self.includeContextMenu = includeContextMenu
        self.secondaryTextColor = secondaryTextColor
        self.accentColor = accentColor
        self.likedColor = likedColor ?? ThemePaletteStore.shared.likedColor
        self.readLaterColor = readLaterColor ?? ThemePaletteStore.shared.readLaterColor
        self.isLastOpened = isLastOpened
        self.summaryLineLimit = summaryLineLimit
        self.maxVisibleTags = maxVisibleTags
        self.showRowStats = showRowStats
        self.tagPillStyle = tagPillStyle
        self.displayModel = displayModel ?? BookRowDisplayModel.build(
            book: book,
            ao3Metadata: ao3Metadata,
            hideFanworksTagPill: hideFanworksTagPill
        )
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            titleRow
            authorsRow
            if showRowStats {
                LibraryStatsRow(
                    stats: displayModel.stats,
                    readPercent: bookState?.totalReadPercent,
                    secondaryTextColor: secondaryTextColor
                )
            }
            tagsRow
            if showRowStats {
                statsRow
            }
            descriptionRow
        }
        .onChange(of: book.id) { _, _ in
            optimisticLiked = nil
            optimisticReadLater = nil
        }
        .onChange(of: isLiked) { _, newLiked in
            optimisticLiked = newLiked
        }
        .onChange(of: isInReadLater) { _, newReadLater in
            optimisticReadLater = newReadLater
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
        .onAppear {
            logMissingDisplayedMetadataIfNeeded()
        }

        if includeContextMenu {
            content
                .contextMenu {
                    Button("Open") {
                        onOpen()
                    }
                    Button("Book Info…") {
                        guard let window = LibraryRouter.shared.libraryWindowController?.window ?? NSApp.keyWindow else { return }
                        let libraryWC = window.windowController as? LibraryWindowController
                        BookInfoPresenter.present(
                            book: book,
                            ao3Record: nil,
                            session: LibraryRouter.shared.session,
                            in: window,
                            onFilterTag: libraryWC.map { wc in
                                { [weak wc] tag, field in
                                    wc?.filterLibraryByTag(tag, field: field)
                                }
                            },
                            onOpenInReader: {
                                LibraryRouter.shared.openReaderWindow(book: book)
                            }
                        )
                    }
                    Button("Reveal in Finder") {
                        LibraryRouter.shared.revealInFinder(book: book)
                    }
                    Divider()
                    Button(effectiveLiked ? "Unlike" : "Like") { onLikeToggle() }
                    Button(effectiveReadLater ? "Remove from Read Later" : "Add to Read Later") { onReadLaterToggle() }
                    Button("Mark as Read") { onMarkRead() }
                    Button("Reset Reading Progress") { onResetProgress() }
                    Button("Skip") { onSkip() }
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
                }
                .popover(isPresented: $showCollectionPicker, arrowEdge: .trailing) {
                    CollectionSearchPickerView(
                        calibreIDs: [book.id],
                        onChange: {
                            onCollectionChanged()
                        },
                        onComplete: {
                            showCollectionPicker = false
                        }
                    )
                }
        } else {
            content
        }
    }

    // MARK: - Row sections

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RowTitleButton(text: book.displayTitle, font: .headline, lineLimit: 1,
                           help: "Open", action: onOpen)
            if let searchBadge {
                searchBadgePill(searchBadge)
            }
            if let series = book.displaySeries {
                Text("·").foregroundStyle(.tertiary)
                Text(series).font(.subheadline).foregroundStyle(secondaryTextColor).lineLimit(1)
            }
            Spacer()
            singletonSeriesWarningButton
            Button(action: {
                let next = !effectiveLiked
                optimisticLiked = next
                onLikeToggle()
            }, label: {
                Image(systemName: effectiveLiked ? "heart.fill" : "heart")
                    .font(.system(size: 14))
                    .foregroundStyle(effectiveLiked ? likedColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            })
            .buttonStyle(.borderless)
            .help(effectiveLiked ? "Unlike" : "Like")
            .accessibilityLabel(effectiveLiked ? "Unlike" : "Like")
            Button(action: {
                let next = !effectiveReadLater
                optimisticReadLater = next
                onReadLaterToggle()
            }, label: {
                Image(systemName: effectiveReadLater ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 14))
                    .foregroundStyle(effectiveReadLater ? readLaterColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            })
            .buttonStyle(.borderless)
            .help(effectiveReadLater ? "Remove from Read Later" : "Add to Read Later")
            .accessibilityLabel(effectiveReadLater ? "Remove from Read Later" : "Add to Read Later")
            if isLastOpened {
                Text("›")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 12, height: 24)
                    .help("Last opened")
                    .accessibilityLabel("Last opened")
            }
        }
    }

    private func searchBadgePill(_ badge: SearchMatchBadge) -> some View {
        HStack(spacing: 3) {
            Image(systemName: badge.systemImage)
                .font(.caption2)
            Text(badge.label)
                .font(.caption2.weight(.medium))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(badge.tintColor.opacity(0.12))
        )
        .foregroundColor(badge.tintColor)
    }

    @ViewBuilder
    private var singletonSeriesWarningButton: some View {
        if !singletonSeriesWarnings.isEmpty {
            SingletonSeriesWarningButton(warnings: singletonSeriesWarnings)
        }
    }

    @ViewBuilder
    private var authorsRow: some View {
        if !book.authors.isEmpty {
            HStack(spacing: 4) {
                ForEach(book.authors, id: \.self) { author in
                    Button {
                        guard RowClickPolicy.shouldHandleCurrentClick else { return }
                        onAuthorTap(author)
                    } label: {
                        Text(author)
                            .font(.subheadline).foregroundStyle(secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                    .help("Filter by \(author)")
                    if author != book.authors.last {
                        Text("·").foregroundStyle(.tertiary).font(.subheadline)
                    }
                }
            }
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
            FlowLayout(spacing: 4, hitMap: tagPillHitMap) {
                ForEach(sliced.shown) { pill in
                    tagPill(pill, isSelected: false)
                        .contentShape(Capsule())
                        .onTapGesture {
                            guard RowClickPolicy.shouldHandleCurrentClick else { return }
                            onTagTap(pill.label, pill.field)
                        }
                        .pointerStyle(.link)
                }
                if totalHidden > 0 {
                    AO3TagPill(label: "+\(totalHidden)", role: .freeform, style: tagPillStyle)
                        .help(overflowTooltip)
                }
            }
            .overlay {
                TagPillContextMenuOverlay(
                    hitMap: tagPillHitMap,
                    pills: sliced.shown,
                    onFilter: onTagTap,
                    onExclude: onTagExclude,
                    onBlock: onTagBlock
                )
            }
        }
    }

    @ViewBuilder
    private var statsRow: some View {
        let kudosText  = book.displayKudos
        let ao3Kudos = book.kudos == nil ? ao3Metadata?.kudosCount : nil
        if !kudosText.isEmpty || ao3Kudos != nil {
            HStack(spacing: 14) {
                if !kudosText.isEmpty { LibraryStatChip(label: kudosText, icon: "heart", color: secondaryTextColor) }
                if let ao3Kudos { LibraryStatChip(label: WordCountFormatting.kudosLabel(ao3Kudos), icon: "heart", color: secondaryTextColor) }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var descriptionRow: some View {
        if summaryLineLimit > 0, let description = displayModel.description {
            RowDescriptionPreview(
                content: description,
                lineLimit: summaryLineLimit,
                textColor: secondaryTextColor,
                onShowFullDescription: onShowFullDescription
            )
        }
    }

    private func tagPill(_ pill: TagPillDisplay, isSelected: Bool) -> some View {
        AO3TagPill(pill: pill, isSelected: isSelected, style: tagPillStyle)
    }

    private func logMissingDisplayedMetadataIfNeeded() {
        #if DEBUG
        logMissingVisibleWorkMetadata(book: book, ao3Metadata: ao3Metadata, diagnostic: ao3ExtractionDiagnostic)
        #endif
    }
}

struct LibraryStatsRow: View {
    let stats: LibraryStats
    var readPercent: Double?
    var secondaryTextColor: Color = .secondary

    var body: some View {
        let items = stats.chipItems
        let hasPercent = readPercent != nil
        if !items.isEmpty || hasPercent {
            HStack(spacing: 14) {
                ForEach(items, id: \.label) { item in
                    LibraryStatChip(label: item.label, icon: item.systemImage, color: secondaryTextColor)
                }
                if let pct = readPercent {
                    LibraryStatChip(label: String(format: "%.0f%% read", min(pct, 1.0) * 100), icon: "book.pages", color: secondaryTextColor)
                }
                Spacer()
            }
            .frame(minHeight: 16)
        }
    }
}

private struct LibraryStatChip: View {
    let label: String
    let icon: String
    var color: Color = .secondary

    var body: some View {
        Label(label, systemImage: icon)
            .font(.caption2)
            .imageScale(.small)
            .lineLimit(1)
            .foregroundStyle(color)
    }
}

struct RowDescriptionPopoverView: View {
    let content: RowDescriptionContent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(content.sections.enumerated()), id: \.offset) { entry in
                    let section = entry.element
                    VStack(alignment: .leading, spacing: 4) {
                        if let title = section.title {
                            Text(title).font(.headline)
                        }
                        Text(section.text)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .frame(width: 480, height: 420)
    }
}

struct RowDescriptionPreview: View {
    let content: RowDescriptionContent
    var lineLimit: Int = RowDescriptionLimit.lines
    var textColor: Color = .secondary
    var onShowFullDescription: ((RowDescriptionContent) -> Void)?

    @State private var showFullDescription = false

    private var effectiveLineLimit: Int {
        min(max(lineLimit, 0), 10)
    }

    private var showsMore: Bool {
        guard effectiveLineLimit > 0 else { return false }
        if content.isCharacterTruncated { return true }
        if content.previewText.count >= 600 { return true }
        var newlineCount = 0
        for char in content.previewText where char == "\n" {
            newlineCount += 1
            if newlineCount >= effectiveLineLimit { return true }
        }
        return false
    }

    var body: some View {
        let base = VStack(alignment: .leading, spacing: 2) {
            Text(content.previewText)
                .font(.caption)
                .foregroundStyle(textColor)
                .lineLimit(effectiveLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false)

            if showsMore {
                HStack {
                    Spacer(minLength: 0)
                    Button("More…") {
                        if let onShowFullDescription {
                            onShowFullDescription(content)
                        } else {
                            showFullDescription = true
                        }
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .help("Show full description")
                    .accessibilityLabel("Show full description")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if onShowFullDescription == nil {
            base.popover(isPresented: $showFullDescription, arrowEdge: .trailing) {
                RowDescriptionPopoverView(content: content)
            }
        } else {
            base
        }
    }
}
