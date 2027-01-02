// SPDX-License-Identifier: GPL-3.0-only
import AppKit

extension NSToolbarItem.Identifier {
    static let readerTOC         = NSToolbarItem.Identifier("ambrosia.reader.toc")
    static let readerSearch      = NSToolbarItem.Identifier("ambrosia.reader.search")
    static let readerAnnotations = NSToolbarItem.Identifier("ambrosia.reader.annotations")
    static let readerNavigation  = NSToolbarItem.Identifier("ambrosia.reader.navigation")
    static let readerLike        = NSToolbarItem.Identifier("ambrosia.reader.like")
    static let readerReadLater   = NSToolbarItem.Identifier("ambrosia.reader.readlater")
    static let readerAppearance  = NSToolbarItem.Identifier("ambrosia.reader.appearance")
    static let readerInfo        = NSToolbarItem.Identifier("ambrosia.reader.info")
}

/// Dedicated `NSToolbarDelegate` extracted from `ReaderWindowController`.
/// Owns reader toolbar item construction, standardized 13pt SF Symbol sizing,
/// and weak references to mutable chrome controls.
@MainActor
final class ReaderToolbarController: NSObject, NSToolbarDelegate {

    static let toolbarIdentifier = NSToolbar.Identifier("ReaderWindowToolbar")
    static let toolbarSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    struct Actions {
        var tocClicked: (Any?) -> Void = { _ in }
        var searchClicked: (Any?) -> Void = { _ in }
        var annotationsClicked: (Any?) -> Void = { _ in }
        var prevPageClicked: () -> Void = {}
        var nextPageClicked: () -> Void = {}
        var likeClicked: () -> Void = {}
        var readLaterClicked: () -> Void = {}
        var appearanceClicked: (NSButton) -> Void = { _ in }
        var infoClicked: () -> Void = {}
    }

    private let preferences: ReaderPreferences
    private let actions: Actions

    weak var pageLabel: NSTextField?
    weak var prevButton: NSButton?
    weak var nextButton: NSButton?
    weak var likeButton: NSButton?
    weak var readLaterButton: NSButton?
    weak var appearanceButton: NSButton?

    init(
        preferences: ReaderPreferences = ReaderHostContext.defaultPreferences,
        actions: Actions = Actions()
    ) {
        self.preferences = preferences
        self.actions = actions
        super.init()
    }

    static func tooltip(
        _ title: String,
        action: RebindableAction,
        preferences: ReaderPreferences = ReaderHostContext.defaultPreferences
    ) -> String {
        if let shortcut = preferences.keyBindings[action]?.displayString, !shortcut.isEmpty {
            return "\(title) (\(shortcut))"
        }
        return title
    }

    func updatePageProgress(_ text: String, canGoPrev: Bool = true, canGoNext: Bool = true) {
        pageLabel?.stringValue = text
        prevButton?.isEnabled = canGoPrev
        nextButton?.isEnabled = canGoNext
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .readerTOC,
            .readerSearch,
            .readerAnnotations,
            .flexibleSpace,
            .readerNavigation,
            .flexibleSpace,
            .readerLike,
            .readerReadLater,
            .readerInfo,
            .readerAppearance
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .readerTOC,
            .readerSearch,
            .readerAnnotations,
            .readerNavigation,
            .readerLike,
            .readerReadLater,
            .readerInfo,
            .readerAppearance,
            .flexibleSpace,
            .space
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case .readerTOC:
            return makeButtonItem(
                identifier,
                label: "Table of Contents",
                toolTip: Self.tooltip("Table of Contents", action: .showTOCSidebar, preferences: preferences),
                symbol: "list.bullet",
                action: #selector(handleTOCClicked(_:))
            )

        case .readerSearch:
            return makeButtonItem(
                identifier,
                label: "Search in Book",
                toolTip: Self.tooltip("Search in Book", action: .toggleFindBar, preferences: preferences),
                symbol: "magnifyingglass",
                action: #selector(handleSearchClicked(_:))
            )

        case .readerAnnotations:
            return makeButtonItem(
                identifier,
                label: "Annotations",
                toolTip: Self.tooltip("Annotations", action: .showAnnotationSidebar, preferences: preferences),
                symbol: "highlighter",
                action: #selector(handleAnnotationsClicked(_:))
            )

        case .readerNavigation:
            return makeNavigationItem(identifier)

        case .readerLike:
            return makeLikeItem(identifier)

        case .readerReadLater:
            return makeReadLaterItem(identifier)

        case .readerAppearance:
            return makeAppearanceItem(identifier)

        case .readerInfo:
            return makeButtonItem(
                identifier,
                label: "Info",
                toolTip: "Work Info & Preface (⌘I)",
                symbol: "info.circle",
                action: #selector(handleInfoClicked)
            )

        default:
            return nil
        }
    }

    // MARK: - Item Builders

    private func makeButtonItem(
        _ identifier: NSToolbarItem.Identifier,
        label: String,
        toolTip: String? = nil,
        symbol: String,
        action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.toolTip = toolTip ?? label
        item.view = makeToolbarButton(symbol: symbol, accessibilityDescription: label, action: action)
        return item
    }

    private func makeNavigationItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Navigation"
        item.toolTip = "Previous / Next Page"

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 3
        stack.alignment = .centerY

        let prev = NSButton(
            image: NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Previous Page")?
                .withSymbolConfiguration(Self.toolbarSymbolConfig) ?? NSImage(),
            target: self,
            action: #selector(handlePrevPageClicked)
        )
        prev.bezelStyle = .toolbar
        prev.isBordered = true
        prev.toolTip = "Previous Page (⌘← / Shift-Space)"
        prevButton = prev

        let label = NSTextField(labelWithString: "1 / 1")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        pageLabel = label

        let next = NSButton(
            image: NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Next Page")?
                .withSymbolConfiguration(Self.toolbarSymbolConfig) ?? NSImage(),
            target: self,
            action: #selector(handleNextPageClicked)
        )
        next.bezelStyle = .toolbar
        next.isBordered = true
        next.toolTip = "Next Page (⌘→ / Space)"
        nextButton = next

        stack.addArrangedSubview(prev)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(next)

        item.view = stack
        return item
    }

    private func makeToolbarButton(symbol: String, accessibilityDescription: String, action: Selector) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(Self.toolbarSymbolConfig) ?? NSImage(),
            target: self,
            action: action
        )
        button.bezelStyle = .toolbar
        button.isBordered = true
        return button
    }

    private func makeLikeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Like"
        item.toolTip = "Like this work"

        let button = makeToolbarButton(
            symbol: "heart",
            accessibilityDescription: "Like",
            action: #selector(handleLikeClicked)
        )
        likeButton = button

        item.view = button
        return item
    }

    private func makeReadLaterItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Read Later"
        item.toolTip = "Add to Read Later"

        let button = makeToolbarButton(
            symbol: "bookmark",
            accessibilityDescription: "Read Later",
            action: #selector(handleReadLaterClicked)
        )
        readLaterButton = button

        item.view = button
        return item
    }

    private func makeAppearanceItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Appearance"
        item.toolTip = "Appearance (Aa)"

        let button = makeToolbarButton(
            symbol: "textformat.size",
            accessibilityDescription: "Appearance",
            action: #selector(handleAppearanceClicked(_:))
        )
        appearanceButton = button

        item.view = button
        return item
    }

    // MARK: - Action Trampolines

    @objc private func handleTOCClicked(_ sender: Any?) { actions.tocClicked(sender) }
    @objc private func handleSearchClicked(_ sender: Any?) { actions.searchClicked(sender) }
    @objc private func handleAnnotationsClicked(_ sender: Any?) { actions.annotationsClicked(sender) }
    @objc private func handlePrevPageClicked() { actions.prevPageClicked() }
    @objc private func handleNextPageClicked() { actions.nextPageClicked() }
    @objc private func handleLikeClicked() { actions.likeClicked() }
    @objc private func handleReadLaterClicked() { actions.readLaterClicked() }
    @objc private func handleAppearanceClicked(_ sender: NSButton) { actions.appearanceClicked(sender) }
    @objc private func handleInfoClicked() { actions.infoClicked() }
}
