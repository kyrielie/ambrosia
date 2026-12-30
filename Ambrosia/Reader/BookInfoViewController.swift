// BookInfoViewController.swift
import AppKit
import SwiftUI

/// Formats raw HTML book summaries into clean multi-paragraph plain text,
/// preserving `<p>`, `</p>`, `<br>`, and `</div>` paragraph boundaries.
enum BookInfoSummaryFormatter {
    private static let brRegex = try? NSRegularExpression(pattern: #"<\s*br\s*/?\s*>"#, options: .caseInsensitive)
    private static let blockCloseRegex = try? NSRegularExpression(pattern: #"</\s*(p|div|blockquote|li)\s*>"#, options: .caseInsensitive)
    private static let blockOpenRegex = try? NSRegularExpression(pattern: #"<\s*(p|div|blockquote|li)(\s+[^>]*)?>"#, options: .caseInsensitive)
    private static let tagStripRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])

    private static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    static func format(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        text = replace(brRegex, in: text, with: "\n")
        text = replace(blockCloseRegex, in: text, with: "\n\n")
        text = replace(blockOpenRegex, in: text, with: "")
        text = replace(tagStripRegex, in: text, with: "")

        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&#x27;", "'"),
            ("&mdash;", " - "),
            ("&ndash;", "-"),
            ("&hellip;", "...")
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }

        let lines = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        var paragraphs: [String] = []
        var emptyRun = 0
        for line in lines {
            if line.isEmpty {
                emptyRun += 1
                if emptyRun == 1, !paragraphs.isEmpty {
                    paragraphs.append("")
                }
            } else {
                emptyRun = 0
                paragraphs.append(line)
            }
        }
        while paragraphs.last?.isEmpty == true {
            paragraphs.removeLast()
        }
        return paragraphs.joined(separator: "\n")
    }
}

/// Lean macOS-native Book Info sheet hosted in SwiftUI with unified Ambrosia
/// theme styling, interactive AO3 tag pills, and preserved summary paragraphs.
@MainActor
final class BookInfoViewController: NSViewController {
    private static let sheetWidth: CGFloat = 520
    private static let baseHeight: CGFloat = 460
    private static let ao3Height: CGFloat = 620

    private let book: CalibreBook
    private let ao3: AO3MetadataRecord?
    private let epubURL: URL?
    private let session: LibrarySession?
    private let onFilterTag: ((String, FilterField) -> Void)?
    private let onOpenInReader: (() -> Void)?
    private var appearanceSync: AmbrosiaWindowAppearanceSync?

    init(
        book: CalibreBook,
        ao3: AO3MetadataRecord?,
        epubURL: URL? = nil,
        session: LibrarySession? = nil,
        onFilterTag: ((String, FilterField) -> Void)? = nil,
        onOpenInReader: (() -> Void)? = nil
    ) {
        self.book = book
        self.ao3 = ao3
        self.epubURL = epubURL
        self.session = session
        self.onFilterTag = onFilterTag
        self.onOpenInReader = onOpenInReader
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let height: CGFloat = ao3 != nil ? Self.ao3Height : Self.baseHeight
        let rootView = BookInfoSheetView(
            book: book,
            ao3: ao3,
            epubURL: epubURL,
            session: session,
            hostWindowProvider: { [weak self] in self?.view.window },
            onFilterTag: onFilterTag.map { handler in
                { [weak self] tag, field in
                    handler(tag, field)
                    self?.dismiss(nil)
                }
            },
            onOpenInReader: onOpenInReader.map { handler in
                { [weak self] in
                    self?.dismiss(nil)
                    handler()
                }
            },
            onDismiss: { [weak self] in
                self?.dismiss(nil)
            }
        )
        .ambrosiaWindowStyling(role: .window, scope: .library)
        .preventInitialButtonFocus()

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: Self.sheetWidth, height: height)
        self.view = hostingView
        self.preferredContentSize = NSSize(width: Self.sheetWidth, height: height)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if let window = view.window {
            appearanceSync = AmbrosiaWindowAppearanceSync(window: window, scope: .library)
            window.makeFirstResponder(nil)
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        appearanceSync?.stop()
        appearanceSync = nil
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss(nil)
    }
}

private struct BookInfoSheetView: View {
    private static let labelColumnWidth: CGFloat = 110

    let book: CalibreBook
    let ao3: AO3MetadataRecord?
    let epubURL: URL?
    let session: LibrarySession?
    let hostWindowProvider: () -> NSWindow?
    let onFilterTag: ((String, FilterField) -> Void)?
    let onOpenInReader: (() -> Void)?
    let onDismiss: () -> Void

    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var effectiveIsDark: Bool {
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: systemColorScheme)
    }

    private var resolvedAccent: Color {
        themeStore.resolvedAccentColor(isDark: effectiveIsDark)
    }

    @State private var loadedCoverImage: NSImage?
    @State private var cachedSummary: String?

    private var coverFileURL: URL? {
        let libraryRoot = session?.activePath.map(URL.init(fileURLWithPath:))
            ?? AppDelegate.shared?.session.activePath.map(URL.init(fileURLWithPath:))
        guard let libraryRoot else { return nil }
        return book.coverURL(libraryRoot: libraryRoot)
    }

    private var formattedSummary: String {
        if let cachedSummary { return cachedSummary }
        guard let raw = book.displayComment, !raw.isEmpty else { return "" }
        return BookInfoSummaryFormatter.format(raw)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)
                .task(id: book.id) {
                    if let raw = book.displayComment, !raw.isEmpty {
                        cachedSummary = BookInfoSummaryFormatter.format(raw)
                    } else {
                        cachedSummary = ""
                    }
                    let targetURL = coverFileURL
                    let imageData = await Task.detached(priority: .utility) { () -> Data? in
                        guard let targetURL, FileManager.default.fileExists(atPath: targetURL.path) else {
                            return nil
                        }
                        return try? Data(contentsOf: targetURL)
                    }.value
                    loadedCoverImage = imageData.flatMap { NSImage(data: $0) }
                }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if let ao3 {
                        ao3MetadataRows(ao3)
                    } else {
                        genericMetadataRows
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            footerBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .environment(\.ao3TagPillStyle, AO3TagPillStyle.current(store: themeStore, isDark: effectiveIsDark))
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 14) {
            if let cover = loadedCoverImage {
                Image(nsImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.xs, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.xs, style: .continuous)
                            .stroke(themeStore.resolvedHairline(isDark: effectiveIsDark), lineWidth: 0.5)
                    )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(book.displayTitle.isEmpty ? "Untitled Document" : book.displayTitle)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                authorLine

                if let storyURLString = ao3?.storyURL, let storyURL = URL(string: storyURLString) {
                    Button {
                        NSWorkspace.shared.open(storyURL)
                    } label: {
                        HStack(spacing: 4) {
                            Text("View Work on Archive of Our Own")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(resolvedAccent)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var authorLine: some View {
        if let authors = ao3?.authors, !authors.isEmpty {
            FlowLayout(spacing: 4) {
                Text("By")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach(Array(authors.enumerated()), id: \.offset) { idx, author in
                    let name = author.pseud ?? author.username
                    let urlString = author.profileURL ?? "https://archiveofourown.org/users/\(author.username)/pseuds/\(name)"
                    let suffix = idx < authors.count - 1 ? "," : ""
                    if let url = URL(string: urlString) {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Text("\(name)\(suffix)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(resolvedAccent)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .contextMenu {
                            if let onFilterTag {
                                Button("Filter by Author \"\(name)\"") {
                                    onFilterTag(name, .authorName)
                                }
                            }
                            Button("Copy Author") {
                                copyToPasteboard(name)
                            }
                            Button("Open on AO3") {
                                NSWorkspace.shared.open(url)
                            }
                            if let session {
                                Divider()
                                Button("Blacklist Author \"\(name)\"...", role: .destructive) {
                                    BlockedMenuBuilder.confirmAndAddRule(
                                        field: .author,
                                        value: name,
                                        session: session,
                                        window: hostWindowProvider()
                                    )
                                }
                            }
                        }
                    } else {
                        Text("\(name)\(suffix)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            let authorText = book.displayAuthors.isEmpty ? "Unknown Author" : book.displayAuthors
            Text("By \(authorText)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    // MARK: - Metadata Rows

    @ViewBuilder
    private func ao3MetadataRows(_ ao3: AO3MetadataRecord) -> some View {
        if let rating = ao3.rating, !rating.isEmpty {
            pillRow(label: "Rating:", tags: [rating], role: .rating, filterField: .rating, visibilityField: .rating)
        }
        if !ao3.warnings.isEmpty {
            pillRow(label: "Archive Warning:", tags: ao3.warnings, role: .warning, filterField: .warning, visibilityField: .warning)
        }
        if !ao3.categories.isEmpty {
            pillRow(label: "Category:", tags: ao3.categories, role: .category, filterField: .category, visibilityField: .tag)
        }
        if !ao3.fandoms.isEmpty {
            pillRow(label: "Fandom:", tags: ao3.fandoms, role: .fandom, filterField: .tag, visibilityField: .tag)
        }
        if !ao3.relationships.isEmpty {
            pillRow(
                label: "Relationships:",
                tags: ao3.relationships,
                role: .relationship,
                filterField: .tag,
                visibilityField: .tag,
                highlightFirst: true
            )
        }
        if !ao3.characters.isEmpty {
            pillRow(label: "Characters:", tags: ao3.characters, role: .character, filterField: .tag, visibilityField: .tag)
        }
        if !ao3.additionalTags.isEmpty {
            pillRow(label: "Additional Tags:", tags: ao3.additionalTags, role: .freeform, filterField: .tag, visibilityField: .tag)
        }
        if !ao3.series.isEmpty {
            seriesRow(ao3.series)
        }
        if let lang = ao3.language, !lang.isEmpty {
            plainRow(label: "Language:", value: lang)
        }
        if !ao3.ao3Collections.isEmpty {
            pillRow(
                label: "Collections:",
                tags: ao3.ao3Collections,
                role: .unknown,
                filterField: .collection,
                visibilityField: .tag,
                isCollection: true
            )
        }

        let statsText = buildStatsText(ao3)
        if !statsText.isEmpty {
            plainRow(label: "Stats:", value: statsText)
        }

        if !formattedSummary.isEmpty {
            summaryRow(formattedSummary)
        }
    }

    @ViewBuilder
    private var genericMetadataRows: some View {
        if !book.displayAuthors.isEmpty {
            plainRow(label: "Authors:", value: book.displayAuthors)
        }
        if let series = book.displaySeries, !series.isEmpty {
            plainRow(label: "Series:", value: series)
        }
        if let words = book.wordCount {
            plainRow(label: "Words:", value: words.formatted(.number))
        }
        if !book.tags.isEmpty {
            pillRow(label: "Tags:", tags: book.tags, role: .freeform, filterField: .tag, visibilityField: .tag)
        }
        if !formattedSummary.isEmpty {
            summaryRow(formattedSummary)
        }
    }

    private func buildStatsText(_ ao3: AO3MetadataRecord) -> String {
        var parts: [String] = []
        if let pub = ao3.publishedDate { parts.append("Published: \(pub)") }
        if let upd = ao3.updatedDate, upd != ao3.publishedDate { parts.append("Updated: \(upd)") }
        if let words = ao3.wordCount { parts.append("Words: \(words.formatted(.number))") }
        if let ch = ao3.chapterCurrent {
            parts.append("Chapters: \(ch)/\(ao3.chapterTotal.map(String.init) ?? "?")")
        }
        if let kudos = ao3.kudosCount { parts.append("Kudos: \(kudos.formatted(.number))") }
        parts.append("Status: \(ao3.isComplete ? "Complete" : "In Progress")")
        return parts.joined(separator: "  ·  ")
    }

    private func rowContainer<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(width: Self.labelColumnWidth, alignment: .trailing)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func plainRow(label: String, value: String) -> some View {
        rowContainer(label: label) {
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func seriesRow(_ series: [AO3MetadataRecord.SeriesEntry]) -> some View {
        rowContainer(label: "Series:") {
            FlowLayout(spacing: 4) {
                ForEach(Array(series.enumerated()), id: \.offset) { idx, entry in
                    let suffix = idx < series.count - 1 ? ";" : ""
                    HStack(spacing: 0) {
                        Text("Part \(entry.index) of ")
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                        if let ao3ID = entry.ao3ID,
                           let url = URL(string: "https://archiveofourown.org/series/\(ao3ID)") {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Text("\(entry.name)\(suffix)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(resolvedAccent)
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                            .contextMenu {
                                if let onFilterTag {
                                    Button("Filter by Series \"\(entry.name)\"") {
                                        onFilterTag(entry.name, .series)
                                    }
                                }
                                Button("Copy Series Name") {
                                    copyToPasteboard(entry.name)
                                }
                                Button("Open on AO3") {
                                    NSWorkspace.shared.open(url)
                                }
                                if let session {
                                    Divider()
                                    Button("Blacklist Series \"\(entry.name)\"...", role: .destructive) {
                                        BlockedMenuBuilder.confirmAndAddRule(
                                            field: .series,
                                            value: entry.name,
                                            session: session,
                                            window: hostWindowProvider()
                                        )
                                    }
                                }
                            }
                        } else {
                            Text("\(entry.name)\(suffix)")
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }

    private func pillRow(
        label: String,
        tags: [String],
        role: AO3TagRole,
        filterField: FilterField,
        visibilityField: VisibilityRuleField,
        isCollection: Bool = false,
        highlightFirst: Bool = false
    ) -> some View {
        rowContainer(label: label) {
            FlowLayout(spacing: 5) {
                ForEach(Array(tags.enumerated()), id: \.offset) { index, tag in
                    let resolvedRole: AO3TagRole = {
                        if role == .relationship && tag.contains("&") && !tag.contains("/") {
                            return .platonicRelationship
                        }
                        return role
                    }()
                    let isFirst = highlightFirst && index == 0
                    let targetURL = isCollection
                        ? AO3LinkParser.collectionURL(for: tag)
                        : AO3LinkParser.tagURL(for: tag)

                    Button {
                        if let onFilterTag {
                            onFilterTag(tag, filterField)
                        } else if let targetURL {
                            NSWorkspace.shared.open(targetURL)
                        }
                    } label: {
                        AO3TagPill(
                            label: tag,
                            role: resolvedRole,
                            isFirstListed: isFirst
                        )
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(onFilterTag != nil ? "Click to filter library by \"\(tag)\" (right-click for more)" : "Click to open \"\(tag)\" on AO3")
                    .contextMenu {
                        if let onFilterTag {
                            Button("Filter by \"\(tag)\"") {
                                onFilterTag(tag, filterField)
                            }
                        }
                        Button("Copy Tag") {
                            copyToPasteboard(tag)
                        }
                        if let targetURL {
                            Button("Open on AO3") {
                                NSWorkspace.shared.open(targetURL)
                            }
                        }
                        if let session {
                            Divider()
                            Button("Blacklist \"\(tag)\"...", role: .destructive) {
                                BlockedMenuBuilder.confirmAndAddRule(
                                    field: visibilityField,
                                    value: tag,
                                    session: session,
                                    window: hostWindowProvider()
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func summaryRow(_ summary: String) -> some View {
        rowContainer(label: "Summary:") {
            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let epubURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([epubURL])
                }
                .controlSize(.regular)

                BookInfoShareButton(url: epubURL)
            }

            Spacer()

            if let onOpenInReader {
                Button("Open in Reader") {
                    onOpenInReader()
                }
                .controlSize(.regular)
            }

            Button("Done") {
                onDismiss()
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.regular)
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Bridges `NSSharingServicePicker` cleanly into SwiftUI so the Book Info footer
/// preserves native macOS Share sheet anchoring.
private struct BookInfoShareButton: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share", target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.url = url
    }

    final class Coordinator: NSObject {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        @MainActor @objc func share(_ sender: NSButton) {
            let picker = NSSharingServicePicker(items: [url])
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
    }
}
