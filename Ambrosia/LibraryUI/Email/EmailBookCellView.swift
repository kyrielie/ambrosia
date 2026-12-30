import AppKit
import SwiftUI

// MARK: - EmailBookCellView

/// Multi-line sidebar card: title / author / stats / optional series info / AO3 pills / inline progress row.
/// `likeButton`/`readLaterButton` are 34×34pt and centered on the cell's own
/// `centerYAnchor` (not `titleLabel`'s) so they sit in the middle of the full
/// row height rather than clustering near the top edge next to the title.
final class EmailBookCellView: NSTableCellView {

    private let contentStack    = NSStackView()
    private let titleLabel      = NSTextField(labelWithString: "")
    private let authorLabel     = NSTextField(labelWithString: "")
    private let statsClip       = NSView()
    private let statsStack      = NSStackView()
    private let seriesInfoLabel = NSTextField(labelWithString: "")
    private let metadataClip    = NSView()
    private let metadataStack   = NSStackView()
    private let progressLabel   = NSTextField(labelWithString: "")
    private let progressTrack   = NSView()
    private let progressFill    = NSView()
    private let likeButton      = NSButton()
    private let readLaterButton = NSButton()
    private var representedContextBooks: [CalibreBook] = []
    private var representedItem: LibraryItem?
    private var isLocallyLiked: Bool = false
    private var isLocallyReadLater: Bool = false
    private var currentLikeState: SeriesLikeState = .none
    private var currentReadLaterState: SeriesLikeState = .none
    private var hasReadingProgress: Bool = false
    private var onToggleLiked: ((LibraryItem) -> Void)?
    private var onToggleReadLater: ((LibraryItem) -> Void)?
    private var statChipPool: [(container: NSStackView, icon: NSImageView, label: NSTextField)] = []
    private var lastStats: LibraryStats?

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            updateColorsForBackgroundStyle()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func setupSubviews() {
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 4
        contentStack.detachesHiddenViews = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        likeButton.isBordered = false
        likeButton.bezelStyle = .regularSquare
        likeButton.imagePosition = .imageOnly
        likeButton.target = self
        likeButton.action = #selector(toggleLiked)
        likeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(likeButton)

        readLaterButton.isBordered = false
        readLaterButton.bezelStyle = .regularSquare
        readLaterButton.imagePosition = .imageOnly
        readLaterButton.target = self
        readLaterButton.action = #selector(toggleReadLaterAction)
        readLaterButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(readLaterButton)

        authorLabel.font = NSFont.systemFont(ofSize: 11)
        authorLabel.textColor = .secondaryLabelColor
        authorLabel.lineBreakMode = .byTruncatingTail
        authorLabel.maximumNumberOfLines = 1
        authorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        authorLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        authorLabel.translatesAutoresizingMaskIntoConstraints = false

        statsClip.wantsLayer = true
        statsClip.layer?.masksToBounds = true
        statsClip.translatesAutoresizingMaskIntoConstraints = false

        statsStack.orientation = .horizontal
        statsStack.alignment = .centerY
        statsStack.spacing = 10
        statsStack.distribution = .gravityAreas
        statsStack.translatesAutoresizingMaskIntoConstraints = false
        statsClip.addSubview(statsStack)

        seriesInfoLabel.font = NSFont.systemFont(ofSize: 11)
        seriesInfoLabel.textColor = .secondaryLabelColor
        seriesInfoLabel.lineBreakMode = .byTruncatingTail
        seriesInfoLabel.maximumNumberOfLines = 1
        seriesInfoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        seriesInfoLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        seriesInfoLabel.translatesAutoresizingMaskIntoConstraints = false

        metadataClip.wantsLayer = true
        metadataClip.layer?.masksToBounds = true
        metadataClip.translatesAutoresizingMaskIntoConstraints = false

        metadataStack.orientation = .horizontal
        metadataStack.alignment = .centerY
        metadataStack.spacing = 4
        metadataStack.distribution = .gravityAreas
        metadataStack.translatesAutoresizingMaskIntoConstraints = false
        metadataClip.addSubview(metadataStack)

        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(authorLabel)
        contentStack.addArrangedSubview(statsClip)
        contentStack.addArrangedSubview(seriesInfoLabel)
        contentStack.addArrangedSubview(metadataClip)
        contentStack.setCustomSpacing(2, after: titleLabel)

        progressLabel.font      = NSFont.systemFont(ofSize: 10)
        progressLabel.textColor = .tertiaryLabelColor
        progressLabel.lineBreakMode = .byClipping
        progressLabel.maximumNumberOfLines = 1
        progressLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressLabel)

        progressTrack.wantsLayer = true
        progressTrack.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        progressTrack.layer?.cornerRadius = 2
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressTrack)

        progressFill.wantsLayer = true
        progressFill.layer?.backgroundColor = ThemePaletteStore.shared.resolvedNSAccentColor(isDark: false).cgColor
        progressFill.layer?.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(equalTo: likeButton.leadingAnchor, constant: -9),
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            authorLabel.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            statsClip.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            statsClip.heightAnchor.constraint(equalToConstant: 15),
            seriesInfoLabel.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            metadataClip.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            metadataClip.heightAnchor.constraint(equalToConstant: 18),

            statsStack.leadingAnchor.constraint(equalTo: statsClip.leadingAnchor),
            statsStack.centerYAnchor.constraint(equalTo: statsClip.centerYAnchor),
            statsStack.heightAnchor.constraint(lessThanOrEqualTo: statsClip.heightAnchor),

            likeButton.trailingAnchor.constraint(equalTo: readLaterButton.leadingAnchor, constant: -7),
            likeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            likeButton.widthAnchor.constraint(equalToConstant: 34),
            likeButton.heightAnchor.constraint(equalToConstant: 34),

            readLaterButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            readLaterButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            readLaterButton.widthAnchor.constraint(equalToConstant: 34),
            readLaterButton.heightAnchor.constraint(equalToConstant: 34),

            metadataStack.leadingAnchor.constraint(equalTo: metadataClip.leadingAnchor),
            metadataStack.centerYAnchor.constraint(equalTo: metadataClip.centerYAnchor),
            metadataStack.heightAnchor.constraint(lessThanOrEqualTo: metadataClip.heightAnchor),

            progressLabel.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            progressLabel.topAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 5),
            progressLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 42),

            progressTrack.leadingAnchor.constraint(equalTo: progressLabel.trailingAnchor, constant: 8),
            // Not tied to contentStack.trailing: that anchor is squeezed by the
            // like/read-later icon row above, which has no bearing on this row's
            // own layout. Pinning to the cell's own trailing edge (matching
            // likeButton's -10 inset) gives this row the full margin without
            // unsatisfiable constraints on narrow sidebars.
            progressTrack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            progressTrack.centerYAnchor.constraint(equalTo: progressLabel.centerYAnchor),
            progressTrack.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor)
        ])
    }

    private var progressWidthConstraint: NSLayoutConstraint?
    private var lastProgressFraction: CGFloat = -1
    private var pillPool: [NSTextField] = []
    private var lastPillSignature: [String] = []

    /// Row content for `configure(content:onToggleLiked:onToggleReadLater:)`.
    /// Groups what would otherwise be 7 leading parameters into one value,
    /// leaving the two callbacks as trailing-closure-style parameters.
    struct RowContent {
        var item: LibraryItem
        var readPercent: Double
        var ao3Metadata: AO3MetadataRecord?
        var isLiked: Bool
        var isInReadLater: Bool
        var collectionPills: [String]
        var showCollectionPills: Bool
        var searchBadge: SearchMatchBadge?
        var likeState: SeriesLikeState?
        var readLaterState: SeriesLikeState?
    }

    func configure(
        content: RowContent,
        onToggleLiked: @escaping (LibraryItem) -> Void,
        onToggleReadLater: @escaping (LibraryItem) -> Void
    ) {
        // Keep the cell layer transparent so NSTableRowView's native full-row
        // selection highlight remains visible under custom OKLCH surface palettes.
        wantsLayer = true
        layer?.backgroundColor = nil

        let item = content.item
        let readPercent = content.readPercent
        let ao3Metadata = content.ao3Metadata
        let isLiked = content.isLiked
        let isInReadLater = content.isInReadLater
        let collectionPills = content.collectionPills
        let showCollectionPills = content.showCollectionPills
        representedContextBooks = item.contextBooks
        representedItem = item
        self.onToggleLiked = onToggleLiked
        self.onToggleReadLater = onToggleReadLater
        self.isLocallyLiked = isLiked
        self.isLocallyReadLater = isInReadLater
        updateLikeButtonVisuals(state: content.likeState ?? (isLiked ? .full : .none))
        updateReadLaterButtonVisuals(state: content.readLaterState ?? (isInReadLater ? .full : .none))
        switch item {
        case .book(let book):
            titleLabel.stringValue = book.displayTitle
            authorLabel.stringValue = book.displayAuthors
            if showCollectionPills {
                configureCollectionPills(collectionPills, searchBadge: content.searchBadge)
            } else {
                configureMetadataPills(ao3Metadata, searchBadge: content.searchBadge)
            }
        case .series(let series):
            titleLabel.stringValue = series.seriesName
            authorLabel.stringValue = series.displayAuthors
            if showCollectionPills {
                configureCollectionPills(collectionPills, searchBadge: content.searchBadge)
            } else {
                configureSeriesPills(series, searchBadge: content.searchBadge)
            }
        case .orphanedSeriesEntry(let book, _):
            titleLabel.stringValue = book.displayTitle
            authorLabel.stringValue = book.displayAuthors
            if showCollectionPills {
                configureCollectionPills(collectionPills, searchBadge: content.searchBadge)
            } else {
                configureMetadataPills(ao3Metadata, searchBadge: content.searchBadge)
            }
        }
        configureStatsRow(Self.stats(for: item, ao3Metadata: ao3Metadata))
        configureSeriesInfo(Self.seriesInfoAttributedString(for: item))

        hasReadingProgress = readPercent > 0.01
        if hasReadingProgress {
            let pct = Int((min(readPercent, 1.0) * 100).rounded())
            progressLabel.stringValue = "\(pct)% read"
        } else {
            progressLabel.stringValue = "Unread"
        }

        if hasReadingProgress {
            progressFill.isHidden = false
            let fraction = CGFloat(min(readPercent, 1.0))
            if progressWidthConstraint == nil || abs(fraction - lastProgressFraction) > 0.005 {
                progressWidthConstraint?.isActive = false
                let prop = NSLayoutConstraint(
                    item: progressFill, attribute: .width,
                    relatedBy: .equal,
                    toItem: progressTrack, attribute: .width,
                    multiplier: fraction, constant: 0
                )
                prop.isActive = true
                progressWidthConstraint = prop
                lastProgressFraction = fraction
            }
        } else {
            progressFill.isHidden = true
            if progressWidthConstraint != nil {
                progressWidthConstraint?.isActive = false
                progressWidthConstraint = nil
                lastProgressFraction = -1
            }
        }
        updateColorsForBackgroundStyle()
    }

    private func updateColorsForBackgroundStyle() {
        let isEmphasized = backgroundStyle == .emphasized
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let store = ThemePaletteStore.shared
        let accentNS = store.resolvedNSAccentColor(isDark: isDark)

        if isEmphasized {
            titleLabel.textColor = .white
            authorLabel.textColor = NSColor.white.withAlphaComponent(0.84)
            seriesInfoLabel.textColor = NSColor.white.withAlphaComponent(0.84)
            progressLabel.textColor = NSColor.white.withAlphaComponent(hasReadingProgress ? 0.92 : 0.72)
            progressTrack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.28).cgColor
            progressFill.layer?.backgroundColor = NSColor.white.cgColor
        } else {
            titleLabel.textColor = .labelColor
            authorLabel.textColor = .secondaryLabelColor
            seriesInfoLabel.textColor = .secondaryLabelColor
            progressLabel.textColor = hasReadingProgress ? accentNS : .tertiaryLabelColor
            let hairlineColor = store.resolvedSurfaceHexSet(isDark: isDark).flatMap { NSColor(cssHex: $0.hairline) }
                ?? NSColor.separatorColor.withAlphaComponent(0.45)
            progressTrack.layer?.backgroundColor = hairlineColor.cgColor
            progressFill.layer?.backgroundColor = accentNS.cgColor
        }
        applyActionButtonTints(isEmphasized: isEmphasized)
    }

    private func applyActionButtonTints(isEmphasized: Bool) {
        let inactiveTint: NSColor = isEmphasized ? NSColor.white.withAlphaComponent(0.82) : .secondaryLabelColor
        let likedColor = ThemePaletteStore.shared.nsLikedColor
        likeButton.contentTintColor = currentLikeState == .full
            ? likedColor
            : (currentLikeState == .partial ? likedColor.withAlphaComponent(0.55) : inactiveTint)
        let readLaterColor = ThemePaletteStore.shared.nsReadLaterColor
        readLaterButton.contentTintColor = currentReadLaterState == .full
            ? readLaterColor
            : (currentReadLaterState == .partial ? readLaterColor.withAlphaComponent(0.55) : inactiveTint)
    }

    private func updateLikeButtonVisuals(state: SeriesLikeState) {
        currentLikeState = state
        let liked = state == .full
        let symbol = state == .none ? "heart" : "heart.fill"
        likeButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: liked ? "Unlike" : "Like")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
        applyActionButtonTints(isEmphasized: backgroundStyle == .emphasized)
    }

    private func updateReadLaterButtonVisuals(state: SeriesLikeState) {
        currentReadLaterState = state
        let readLater = state == .full
        readLaterButton.image = NSImage(
            systemSymbolName: state == .none ? "bookmark" : "bookmark.fill",
            accessibilityDescription: readLater ? "Remove from Read Later" : "Add to Read Later"
        )?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
        applyActionButtonTints(isEmphasized: backgroundStyle == .emphasized)
    }

    @objc private func toggleLiked() {
        guard !representedContextBooks.isEmpty else { return }
        isLocallyLiked.toggle()
        updateLikeButtonVisuals(state: isLocallyLiked ? .full : .none)
        if let representedItem { onToggleLiked?(representedItem) }
    }

    @objc private func toggleReadLaterAction() {
        guard !representedContextBooks.isEmpty else { return }
        isLocallyReadLater.toggle()
        updateReadLaterButtonVisuals(state: isLocallyReadLater ? .full : .none)
        if let representedItem { onToggleReadLater?(representedItem) }
    }

    private struct PillSpec {
        let label: String
        let foreground: NSColor
        let background: CGColor
        let key: String
    }

    private func applyPillSpecs(_ specs: [PillSpec]) {
        metadataClip.isHidden = specs.isEmpty
        let signature = specs.map(\.key)
        if signature == lastPillSignature, pillPool.count >= specs.count {
            return
        }
        lastPillSignature = signature

        while pillPool.count < specs.count {
            let pill = Self.makeReusablePill()
            pillPool.append(pill)
            metadataStack.addArrangedSubview(pill)
        }
        for (index, pill) in pillPool.enumerated() {
            if index < specs.count {
                let spec = specs[index]
                pill.stringValue = spec.label
                pill.textColor = spec.foreground
                pill.layer?.backgroundColor = spec.background
                pill.isHidden = false
            } else {
                pill.isHidden = true
            }
        }
    }

    private func configureCollectionPills(_ names: [String], searchBadge: SearchMatchBadge?) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let accentNS = ThemePaletteStore.shared.resolvedNSAccentColor(isDark: isDark)
        let themeKey = "\(isDark ? 1 : 0)|\(ThemePaletteStore.shared.appAccentPalette.rawValue)"
        var specs: [PillSpec] = []
        specs.reserveCapacity(names.count + (searchBadge == nil ? 0 : 1))
        if let searchBadge {
            specs.append(PillSpec(
                label: searchBadge.label,
                foreground: searchBadge.nsColor,
                background: searchBadge.nsColor.withAlphaComponent(0.16).cgColor,
                key: "badge|\(searchBadge.label)"
            ))
        }
        for name in names {
            specs.append(PillSpec(
                label: name,
                foreground: accentNS,
                background: accentNS.withAlphaComponent(0.16).cgColor,
                key: "col|\(themeKey)|\(name)"
            ))
        }
        applyPillSpecs(specs)
    }

    private func configureSeriesPills(_ series: SeriesGroup, searchBadge: SearchMatchBadge?) {
        let store = ThemePaletteStore.shared
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let surface = store.resolvedDerivedSurface(isDark: isDark)
        let palette = store.badgeColorPalette
        let accent = store.appAccentPalette
        let pillStyle = store.badgePillStyle
        let distinguishPlatonic = store.distinguishPlatonic
        let themeKey = "\(isDark ? 1 : 0)|\(palette.rawValue)|\(accent.rawValue)|\(pillStyle.rawValue)|\(distinguishPlatonic ? 1 : 0)|\(surface.card)"
        let maxSidebarPills = 12
        var seen = Set<String>()
        var entries: [(label: String, role: AO3TagRole, key: String)] = []
        entries.reserveCapacity(maxSidebarPills)
        var signature: [String] = []
        signature.reserveCapacity(maxSidebarPills + (searchBadge == nil ? 0 : 1))
        if let searchBadge {
            signature.append("badge|\(searchBadge.label)")
        }
        let buckets: [([String], AO3TagRole)] = [
            (series.allRatings, .rating),
            (series.allFandoms, .fandom),
            (series.allRelationships, .relationship),
            (series.allCharacters, .character),
            (series.allCategories, .category),
            (series.allWarnings, .warning),
            (series.allAdditionalTags, .freeform),
            (series.allTags, .freeform)
        ]
        var count = 0
        outer: for (values, role) in buckets {
            for value in values {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                let key = "ser|\(themeKey)|\(role)|\(trimmed)"
                entries.append((trimmed, role, key))
                signature.append(key)
                count += 1
                if count >= maxSidebarPills { break outer }
            }
        }
        if signature == lastPillSignature, pillPool.count >= signature.count {
            metadataClip.isHidden = signature.isEmpty
            return
        }
        var specs: [PillSpec] = []
        specs.reserveCapacity(signature.count)
        if let searchBadge {
            specs.append(PillSpec(
                label: searchBadge.label,
                foreground: searchBadge.nsColor,
                background: searchBadge.nsColor.withAlphaComponent(0.16).cgColor,
                key: "badge|\(searchBadge.label)"
            ))
        }
        for entry in entries {
            let resolved = BadgeColorTable.colors(
                for: entry.label,
                role: entry.role,
                palette: palette,
                accent: accent,
                pillStyle: pillStyle,
                isDark: isDark,
                surface: surface,
                distinguishPlatonic: distinguishPlatonic
            )
            specs.append(PillSpec(
                label: entry.label,
                foreground: resolved.nsForeground,
                background: resolved.nsBackground.cgColor,
                key: entry.key
            ))
        }
        applyPillSpecs(specs)
    }

    private func configureMetadataPills(_ metadata: AO3MetadataRecord?, searchBadge: SearchMatchBadge?) {
        var signature: [String] = []
        if let searchBadge {
            signature.append("badge|\(searchBadge.label)")
        }
        var entries: [(label: String, role: AO3TagRole, key: String)] = []
        let store = ThemePaletteStore.shared
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let surface = store.resolvedDerivedSurface(isDark: isDark)
        let palette = store.badgeColorPalette
        let accent = store.appAccentPalette
        let pillStyle = store.badgePillStyle
        let distinguishPlatonic = store.distinguishPlatonic
        if let metadata {
            let themeKey = "\(isDark ? 1 : 0)|\(palette.rawValue)|\(accent.rawValue)|\(pillStyle.rawValue)|\(distinguishPlatonic ? 1 : 0)|\(surface.card)"
            var seen = Set<String>()
            let buckets: [([String], AO3TagRole)] = [
                (metadata.fandoms, .fandom),
                (metadata.relationships, .relationship),
                (metadata.characters, .character)
            ]
            for (values, role) in buckets {
                for value in values {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                    let key = "meta|\(themeKey)|\(role)|\(trimmed)"
                    entries.append((trimmed, role, key))
                    signature.append(key)
                }
            }
        }
        if signature == lastPillSignature, pillPool.count >= signature.count {
            metadataClip.isHidden = signature.isEmpty
            return
        }
        var specs: [PillSpec] = []
        specs.reserveCapacity(signature.count)
        if let searchBadge {
            specs.append(PillSpec(
                label: searchBadge.label,
                foreground: searchBadge.nsColor,
                background: searchBadge.nsColor.withAlphaComponent(0.16).cgColor,
                key: "badge|\(searchBadge.label)"
            ))
        }
        for entry in entries {
            let resolved = BadgeColorTable.colors(
                for: entry.label,
                role: entry.role,
                palette: palette,
                accent: accent,
                pillStyle: pillStyle,
                isDark: isDark,
                surface: surface,
                distinguishPlatonic: distinguishPlatonic
            )
            specs.append(PillSpec(
                label: entry.label,
                foreground: resolved.nsForeground,
                background: resolved.nsBackground.cgColor,
                key: entry.key
            ))
        }
        applyPillSpecs(specs)
    }

    private func configureStatsRow(_ stats: LibraryStats) {
        if let lastStats, lastStats == stats {
            statsClip.isHidden = stats.isEmpty
            return
        }
        lastStats = stats
        statsClip.isHidden = stats.isEmpty
        guard !stats.isEmpty else {
            for chip in statChipPool {
                chip.container.isHidden = true
            }
            return
        }

        var items: [(label: String, systemImage: String)] = []
        items.reserveCapacity(4)
        if let chapterText = stats.chapterText {
            items.append((chapterText, stats.isComplete ? "checkmark.circle" : "clock"))
        }
        if let wordText = stats.wordText {
            items.append((wordText, "text.word.spacing"))
        }
        if let publishedText = stats.publishedText {
            items.append(("Pub \(publishedText)", "calendar"))
        }
        if let updatedText = stats.normalizedUpdatedText {
            items.append(("Upd \(updatedText)", "arrow.triangle.2.circlepath"))
        }

        while statChipPool.count < items.count {
            let chip = Self.makeReusableStatChip()
            statChipPool.append(chip)
            statsStack.addArrangedSubview(chip.container)
        }
        for (index, chip) in statChipPool.enumerated() {
            if index < items.count {
                let item = items[index]
                chip.icon.image = NSImage(systemSymbolName: item.systemImage, accessibilityDescription: nil)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .regular))
                chip.label.stringValue = item.label
                chip.container.isHidden = false
            } else {
                chip.container.isHidden = true
            }
        }
    }

    private func configureSeriesInfo(_ attributedText: NSAttributedString?) {
        guard let attributedText, attributedText.length > 0 else {
            seriesInfoLabel.stringValue = ""
            seriesInfoLabel.isHidden = true
            return
        }
        seriesInfoLabel.attributedStringValue = attributedText
        seriesInfoLabel.isHidden = false
    }

    static func stats(for item: LibraryItem, ao3Metadata: AO3MetadataRecord?) -> LibraryStats {
        switch item {
        case .book(let book), .orphanedSeriesEntry(let book, _):
            return BookRowDisplayModel.makeStats(book: book, ao3Metadata: ao3Metadata)
        case .series(let series):
            return SeriesRowDisplayModel.makeStats(series: series, formatDate: SeriesListRow.formatDate)
        }
    }

    static func seriesInfoAttributedString(for item: LibraryItem) -> NSAttributedString? {
        switch item {
        case .series(let series):
            let result = NSMutableAttributedString(
                string: "\(series.works.count) works",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
            if !series.indexRangeText.isEmpty {
                result.append(NSAttributedString(
                    string: "  ·  ",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor.tertiaryLabelColor
                    ]
                ))
                result.append(NSAttributedString(
                    string: series.indexRangeText,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                        .foregroundColor: series.missingIndices.isEmpty
                            ? NSColor.secondaryLabelColor
                            : NSColor.systemOrange
                    ]
                ))
            }
            return result
        case .book(let book):
            guard let series = book.displaySeries, !series.isEmpty else { return nil }
            return NSAttributedString(
                string: series,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        case .orphanedSeriesEntry(let book, let warning):
            let text = book.displaySeries ?? "\(warning.seriesName) #\(warning.seriesIndex)"
            return NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        }
    }

    static func hasMetadataPills(for item: LibraryItem, ao3Metadata: AO3MetadataRecord?) -> Bool {
        switch item {
        case .series(let series):
            return !series.allRatings.isEmpty
                || !series.allFandoms.isEmpty
                || !series.allRelationships.isEmpty
                || !series.allCharacters.isEmpty
                || !series.allCategories.isEmpty
                || !series.allWarnings.isEmpty
                || !series.allAdditionalTags.isEmpty
                || !series.allTags.isEmpty
        case .book, .orphanedSeriesEntry:
            guard let ao3Metadata else { return false }
            return !ao3Metadata.fandoms.isEmpty
                || !ao3Metadata.relationships.isEmpty
                || !ao3Metadata.characters.isEmpty
        }
    }

    static func rowHeight(
        for item: LibraryItem,
        ao3Metadata: AO3MetadataRecord?,
        hasPills: Bool
    ) -> CGFloat {
        let hasStats = !stats(for: item, ao3Metadata: ao3Metadata).isEmpty
        let hasSeriesInfo = seriesInfoAttributedString(for: item) != nil
        return 68
            + (hasStats ? 19 : 0)
            + (hasSeriesInfo ? 18 : 0)
            + (hasPills ? 22 : 0)
    }

    private static func makeReusableStatChip() -> (container: NSStackView, icon: NSImageView, label: NSTextField) {
        let iconView = NSImageView()
        iconView.contentTintColor = .tertiaryLabelColor
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let textField = NSTextField(labelWithString: "")
        textField.font = NSFont.systemFont(ofSize: 10)
        textField.textColor = .tertiaryLabelColor
        textField.lineBreakMode = .byClipping
        textField.maximumNumberOfLines = 1
        textField.setContentCompressionResistancePriority(.required, for: .horizontal)
        textField.setContentHuggingPriority(.required, for: .horizontal)

        let chip = NSStackView(views: [iconView, textField])
        chip.orientation = .horizontal
        chip.alignment = .centerY
        chip.spacing = 3
        chip.setContentCompressionResistancePriority(.required, for: .horizontal)
        chip.setContentHuggingPriority(.required, for: .horizontal)
        return (chip, iconView, textField)
    }

    private static func makeReusablePill() -> NSTextField {
        let pill = NSTextField(labelWithString: "")
        pill.font = NSFont.systemFont(ofSize: 10)
        pill.lineBreakMode = .byTruncatingTail
        pill.maximumNumberOfLines = 1
        pill.drawsBackground = false
        pill.isBezeled = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 7
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        pill.setContentHuggingPriority(.required, for: .horizontal)
        return pill
    }

    private static func metadataPill(label: String, color: NSColor) -> NSTextField {
        let pill = NSTextField(labelWithString: label)
        pill.font = NSFont.systemFont(ofSize: 10)
        pill.textColor = color
        pill.lineBreakMode = .byTruncatingTail
        pill.maximumNumberOfLines = 1
        pill.drawsBackground = false
        pill.isBezeled = false
        pill.wantsLayer = true
        pill.layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
        pill.layer?.cornerRadius = 7
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        pill.setContentHuggingPriority(.required, for: .horizontal)
        return pill
    }

    private static func metadataPill(label: String, resolved: BadgeColorTable.ResolvedColors) -> NSTextField {
        let pill = NSTextField(labelWithString: label)
        pill.font = NSFont.systemFont(ofSize: 10)
        pill.textColor = resolved.nsForeground
        pill.lineBreakMode = .byTruncatingTail
        pill.maximumNumberOfLines = 1
        pill.drawsBackground = false
        pill.isBezeled = false
        pill.wantsLayer = true
        pill.layer?.backgroundColor = resolved.nsBackground.cgColor
        pill.layer?.cornerRadius = 7
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        pill.setContentHuggingPriority(.required, for: .horizontal)
        return pill
    }
}
