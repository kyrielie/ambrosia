// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - Window Controller

@MainActor
final class VisibilityRulesWindowController: ToolWindowController {
    static var shared: VisibilityRulesWindowController?

    private init(session: LibrarySession) {
        super.init(
            title: "Visibility Rules",
            initialSize: NSSize(width: 900, height: 600),
            minSize: NSSize(width: 780, height: 500),
            autosaveName: "AmbrosiaVisibilityRulesWindow"
        )
        setRootView(VisibilityRulesView().environment(session))
    }

    override func windowWillClose(_ notification: Notification) {
        clearRootView()
    }

    static func show(session: LibrarySession) {
        if let existing = shared {
            if !existing.hasRootView {
                existing.setRootView(VisibilityRulesView().environment(session))
            }
            existing.presentWindow()
            return
        }
        let wc = VisibilityRulesWindowController(session: session)
        shared = wc
        wc.presentWindow()
    }
}

// MARK: - Shared Context Menu Builder (Bug 5 Fix)

@MainActor
final class VisibilityClosureMenuItem: NSMenuItem {
    let onSelect: () -> Void

    init(title: String, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(title: title, action: #selector(handleAction), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc func handleAction() {
        onSelect()
    }
}

@MainActor
enum BlockedMenuBuilder {
    static func makeSubmenuItem(
        for books: [CalibreBook],
        ao3Metadata: AO3MetadataRecord?,
        session: LibrarySession?
    ) -> NSMenuItem? {
        guard let session, let primary = books.first else { return nil }
        let submenu = NSMenu()

        for author in primary.authors.prefix(4) {
            submenu.addItem(VisibilityClosureMenuItem(title: "Author: \(author)") {
                confirmAndAddRule(field: .author, value: author, session: session)
            })
        }

        if let seriesName = primary.series, !seriesName.isEmpty {
            submenu.addItem(VisibilityClosureMenuItem(title: "Series: \(seriesName)") {
                confirmAndAddRule(field: .series, value: seriesName, session: session)
            })
        }

        if let workID = ao3Metadata?.workID, !workID.isEmpty {
            submenu.addItem(VisibilityClosureMenuItem(title: "Work ID: \(workID)") {
                confirmAndAddRule(field: .workID, value: workID, session: session)
            })
        }

        var rawTags: [String] = []
        if let ao3Metadata {
            rawTags.append(contentsOf: ao3Metadata.fandoms)
            rawTags.append(contentsOf: ao3Metadata.relationships)
            rawTags.append(contentsOf: ao3Metadata.characters)
            rawTags.append(contentsOf: ao3Metadata.additionalTags)
        }
        rawTags.append(contentsOf: primary.tags)
        let tagCandidates = Array(Set(rawTags)).sorted()

        if !tagCandidates.isEmpty && !submenu.items.isEmpty {
            submenu.addItem(.separator())
        }

        for tag in tagCandidates.prefix(12) {
            submenu.addItem(VisibilityClosureMenuItem(title: "Tag: \(tag)") {
                confirmAndAddRule(field: .tag, value: tag, session: session)
            })
        }

        submenu.addItem(.separator())
        submenu.addItem(VisibilityClosureMenuItem(title: "Manage Visibility Rules…") {
            VisibilityRulesWindowController.show(session: session)
        })

        let rootItem = NSMenuItem(title: "Blacklist…", action: nil, keyEquivalent: "")
        rootItem.submenu = submenu
        return rootItem
    }

    static func confirmAndAddRule(
        field: VisibilityRuleField,
        value: String,
        session: LibrarySession,
        window: NSWindow? = nil
    ) {
        Task { @MainActor in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Blacklist \(field.displayName)?"
            alert.informativeText =
                "Works matching \(field.displayName.lowercased()) \"\(value)\" will be hidden "
                + "from your library. You can manage or remove this rule anytime in Visibility Rules."
            let confirmButton = alert.addButton(withTitle: "Blacklist")
            confirmButton.hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")

            let response = await WindowSheetPresenter.presentAlert(alert, for: window)
            guard response == .alertFirstButtonReturn else { return }
            addRule(field: field, value: value, session: session)
        }
    }

    static func addRule(
        field: VisibilityRuleField,
        value: String,
        session: LibrarySession
    ) {
        Task { @MainActor in
            do {
                _ = try await session.metaDB?.visibilityRuleStore.addVisibilityRule(
                    ruleType: .block,
                    field: field,
                    value: value,
                    matchMode: .exact
                )
                await session.refreshVisibilityRules()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Add Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }
}

// MARK: - Two-Pane Visibility Rules UI

enum VisibilitySelection: Hashable {
    case category(FacetBrowseCategory)
    case workOverrides
    case hiddenWorks
}

struct RecentBlockUndo: Equatable {
    let token: UUID
    var rule: VisibilityRule
    let category: FacetBrowseCategory
    var displayValue: String
    var isCalculatingImpact: Bool
    var impact: VisibilityRuleEngine.ImpactPreview?
}

struct VisibilityRulesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable var prefs = ReaderPreferences.shared

    var effectiveIsDark: Bool {
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: colorScheme)
    }

    var resolvedAccent: Color {
        themeStore.resolvedAccentColor(isDark: effectiveIsDark)
    }

    var resolvedCardFill: Color {
        themeStore.hasCustomSurface
            ? themeStore.resolvedCardBackground(isDark: effectiveIsDark)
            : Color(nsColor: .controlBackgroundColor)
    }
    @Environment(LibrarySession.self) var session

    @State var selection: VisibilitySelection = .category(.additionalTags)
    @State var activeRuleType: VisibilityRuleType = .block
    @State var rules: [VisibilityRule] = []
    @State var tagCategoryMap: [String: FacetBrowseCategory] = [:]
    @State var workInputs: [VisibilityRuleEngine.WorkInput] = []
    @State var hiddenBooks: [CalibreBook] = []
    @State var hiddenRuleByBookID: [Int: VisibilityRule] = [:]

    @State var recentBlockUndo: RecentBlockUndo?
    @State var impactPreviewTask: Task<Void, Never>?
    @State var cancelledUndoTokens: Set<UUID> = []
    @State var nextOptimisticRuleID: Int64 = -1
    @State var showingFilterSheet = false
    @State var draftFilterExpression = FilterExpression()
    @State var statusBannerMessage: String?
    @State var showClearAllConfirmation = false

    @State var manualWorkField: VisibilityRuleField = .workID
    @State var manualWorkValue: String = ""

    var blockRulesCount: Int { rules.filter { $0.ruleType == .block }.count }
    var allowRulesCount: Int { rules.filter { $0.ruleType == .allow }.count }
    var workOverrideRules: [VisibilityRule] {
        rules.filter { $0.field == .workID || $0.field == .calibreID }
    }

    var body: some View {
        VStack(spacing: 0) {
            summaryBar
            Divider()
            if let statusBannerMessage {
                statusBanner(statusBannerMessage)
                Divider()
            }
            HStack(spacing: 0) {
                leftSidebar
                    .frame(width: 280)
                Divider()
                rightDetailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 780, minHeight: 500)
        .surfaceBackground(.window, fallback: Color(nsColor: .windowBackgroundColor))
        .task {
            await reload(refreshInputs: true)
        }
        .onChange(of: session.cachedBlockedIDs) { _, _ in
            Task { await reload(refreshInputs: false) }
        }
        .onChange(of: session.cachedVisibilityRules) { _, _ in
            Task { await reload(refreshInputs: false) }
        }
        .onChange(of: prefs.keepInteractedWorksVisible) { _, _ in
            Task {
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            }
        }
        .onChange(of: selection) { _, newSelection in
            dismissBlockUndo()
            if newSelection == .hiddenWorks && !hiddenBooks.isEmpty && hiddenRuleByBookID.isEmpty {
                Task { await refreshHiddenRuleMatches() }
            }
        }
        .onChange(of: activeRuleType) { _, _ in
            dismissBlockUndo()
        }
        .sheet(isPresented: $showingFilterSheet) {
            FilterDrawerView(
                expression: $draftFilterExpression,
                onApply: {
                    showingFilterSheet = false
                    importFilterExpression(draftFilterExpression, as: activeRuleType)
                },
                onClear: {
                    draftFilterExpression = FilterExpression()
                    showingFilterSheet = false
                },
                onDismiss: {
                    showingFilterSheet = false
                },
                sheetWidth: 640
            )
            .environment(session)
            .frame(minWidth: 640, maxWidth: 640, minHeight: 420)
        }
        .confirmationDialog(
            "Clear all visibility rules?",
            isPresented: $showClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All Rules", role: .destructive) {
                clearAllRules()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every blacklist and whitelist rule in your library.")
        }
    }

    // MARK: - Top Summary & Action Bar

    var summaryBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    selection = (selection == .hiddenWorks) ? .category(.additionalTags) : .hiddenWorks
                } label: {
                    HStack(spacing: 6) {
                        Text("Hidden Works")
                            .font(.callout.weight(.medium))
                        Text("\(hiddenBooks.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(hiddenBooks.isEmpty ? Color.secondary : Color.red)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .background(
                                (hiddenBooks.isEmpty ? Color.secondary : Color.red).opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        selection == .hiddenWorks
                            ? resolvedAccent.opacity(0.14)
                            : resolvedCardFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            selection == .hiddenWorks
                                ? resolvedAccent.opacity(0.45)
                                : Color.primary.opacity(0.12),
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)

                Toggle("Hide Blacklisted", isOn: $prefs.hideBlockedBooks)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Spacer()

                Button("Import from Filter…") {
                    draftFilterExpression = FilterExpression()
                    showingFilterSheet = true
                }
                .controlSize(.small)

                Button("Use Current Library Filter") {
                    if let active = LibraryRouter.shared.libraryWindowController?.toolbarStateForCommands?.filterExpression,
                       !active.isEmpty {
                        importFilterExpression(active, as: activeRuleType)
                    } else {
                        statusBannerMessage = "No active library filter to import."
                    }
                }
                .controlSize(.small)

                if !rules.isEmpty {
                    Button("Clear All…", role: .destructive) {
                        showClearAllConfirmation = true
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Toggle("Keep Liked & Read Later visible", isOn: $prefs.keepInteractedWorksVisible)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Text("\(session.cachedBlockedProtectedCount) protected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.10), in: Capsule())

                Spacer()

                Text("\(blockRulesCount) blacklist, \(allowRulesCount) whitelist")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    func statusBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                statusBannerMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08))
    }

    // MARK: - Left Categorized Overview Sidebar

    var leftSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("METADATA CATEGORIES")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Click chip to remove")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 2)

                ForEach(FacetBrowseCategory.allCases) { category in
                    sidebarCategoryRow(category)
                }

                Text("WORK OVERRIDES")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 2)

                sidebarWorkOverridesRow
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .background(Color.primary.opacity(0.02))
    }

    func sidebarCategoryRow(_ category: FacetBrowseCategory) -> some View {
        let isSelected = selection == .category(category)
        let categoryRules = rules(for: category)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(category.displayName)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer()
                Text(categoryRules.isEmpty ? "None" : "\(categoryRules.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(categoryRules.isEmpty ? .tertiary : .secondary)
            }

            if !categoryRules.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(categoryRules) { rule in
                        removableRuleChip(rule)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? resolvedCardFill : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.primary.opacity(0.14) : Color.clear, lineWidth: 1)
        )
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            selection = .category(category)
        }
    }

    var sidebarWorkOverridesRow: some View {
        let isSelected = selection == .workOverrides
        let overrides = workOverrideRules

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Ignored & Whitelisted Works")
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer()
                Text(overrides.isEmpty ? "None" : "\(overrides.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(overrides.isEmpty ? .tertiary : .secondary)
            }

            if !overrides.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(overrides) { rule in
                        removableRuleChip(rule)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? resolvedCardFill : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.primary.opacity(0.14) : Color.clear, lineWidth: 1)
        )
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            selection = .workOverrides
        }
    }

    func removableRuleChip(_ rule: VisibilityRule) -> some View {
        let tint: Color = rule.ruleType == .block ? .red : .green
        return Button {
            deleteRule(rule)
        } label: {
            HStack(spacing: 4) {
                Text(rule.value)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .strikethrough(!rule.enabled)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
            .overlay(
                Capsule().stroke(tint.opacity(0.32), lineWidth: 1)
            )
            .opacity(rule.enabled ? 1.0 : 0.5)
        }
        .buttonStyle(.plain)
        .help("Click to remove \(rule.ruleType.displayName.lowercased()) rule \"\(rule.value)\"")
    }

}
