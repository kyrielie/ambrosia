// swiftlint:disable file_length
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - Window Controller

@MainActor
final class VisibilityRulesWindowController: ToolWindowController {
    private static var shared: VisibilityRulesWindowController?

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
private final class VisibilityClosureMenuItem: NSMenuItem {
    private let onSelect: () -> Void

    init(title: String, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(title: title, action: #selector(handleAction), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func handleAction() {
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
                _ = try await session.metaDB?.addVisibilityRule(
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

private enum VisibilitySelection: Hashable {
    case category(FacetBrowseCategory)
    case workOverrides
    case hiddenWorks
}

private struct RecentBlockUndo: Equatable {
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
    @Bindable private var prefs = ReaderPreferences.shared

    private var effectiveIsDark: Bool {
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: colorScheme)
    }

    private var resolvedAccent: Color {
        themeStore.resolvedAccentColor(isDark: effectiveIsDark)
    }

    private var resolvedCardFill: Color {
        themeStore.hasCustomSurface
            ? themeStore.resolvedCardBackground(isDark: effectiveIsDark)
            : Color(nsColor: .controlBackgroundColor)
    }
    @Environment(LibrarySession.self) private var session

    @State private var selection: VisibilitySelection = .category(.additionalTags)
    @State private var activeRuleType: VisibilityRuleType = .block
    @State private var rules: [VisibilityRule] = []
    @State private var tagCategoryMap: [String: FacetBrowseCategory] = [:]
    @State private var workInputs: [VisibilityRuleEngine.WorkInput] = []
    @State private var hiddenBooks: [CalibreBook] = []
    @State private var hiddenRuleByBookID: [Int: VisibilityRule] = [:]

    @State private var recentBlockUndo: RecentBlockUndo?
    @State private var impactPreviewTask: Task<Void, Never>?
    @State private var cancelledUndoTokens: Set<UUID> = []
    @State private var nextOptimisticRuleID: Int64 = -1
    @State private var showingFilterSheet = false
    @State private var draftFilterExpression = FilterExpression()
    @State private var statusBannerMessage: String?
    @State private var showClearAllConfirmation = false

    @State private var manualWorkField: VisibilityRuleField = .workID
    @State private var manualWorkValue: String = ""

    private var blockRulesCount: Int { rules.filter { $0.ruleType == .block }.count }
    private var allowRulesCount: Int { rules.filter { $0.ruleType == .allow }.count }
    private var workOverrideRules: [VisibilityRule] {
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

    private var summaryBar: some View {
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
                    if let active = AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.filterExpression,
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

    private func statusBanner(_ message: String) -> some View {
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

    private var leftSidebar: some View {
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

    private func sidebarCategoryRow(_ category: FacetBrowseCategory) -> some View {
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

    private var sidebarWorkOverridesRow: some View {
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

    private func removableRuleChip(_ rule: VisibilityRule) -> some View {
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

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var rightDetailPane: some View {
        switch selection {
        case .category(let category):
            categoryBrowserPane(category)
        case .workOverrides:
            workOverridesPane
        case .hiddenWorks:
            hiddenWorksPane
        }
    }

    private func categoryBrowserPane(_ category: FacetBrowseCategory) -> some View {
        let categoryRules = rules(for: category).filter { $0.ruleType == activeRuleType }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(category.displayName)
                    .font(.title3.weight(.semibold))
                Spacer()
                Picker("Rule Type", selection: $activeRuleType) {
                    Text("Blacklist").tag(VisibilityRuleType.block)
                    Text("Whitelist").tag(VisibilityRuleType.allow)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
            }

            if let recentBlockUndo, recentBlockUndo.category == category {
                blockUndoBanner(recentBlockUndo)
            }

            activeCategoryRulesCard(category: category, categoryRules: categoryRules)

            LibraryFacetBrowserView(
                category: category,
                metaDB: session.metaDB,
                pageSize: 50,
                activeBadge: { value in
                    activeBadge(for: value, in: category)
                },
                customActionLabel: { query in
                    let verb = activeRuleType == .block ? "Blacklist" : "Whitelist"
                    if category == .titleKeywords {
                        return "\(verb) titles containing \"\(query)\""
                    }
                    return "\(verb) exact \"\(query)\""
                },
                onSelectValue: { value in
                    handleFacetSelection(value: value, in: category)
                },
                onAddCustomValue: { value in
                    handleFacetSelection(value: value, in: category)
                }
            )
        }
        .padding(16)
    }

    private func activeCategoryRulesCard(
        category: FacetBrowseCategory,
        categoryRules: [VisibilityRule]
    ) -> some View {
        let headerTitle = activeRuleType == .block
            ? "ACTIVE BLACKLIST (\(categoryRules.count))"
            : "ACTIVE WHITELIST (\(categoryRules.count))"

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(headerTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("CLICK CHIP TO REMOVE")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if categoryRules.isEmpty {
                Text(
                    activeRuleType == .block
                        ? "No blacklisted \(category.displayName.lowercased()) yet. Pick one below."
                        : "No whitelisted \(category.displayName.lowercased()) yet. Whitelist rules override blacklist rules."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if categoryRules.count > 6 {
                ScrollView(.vertical, showsIndicators: true) {
                    FlowLayout(spacing: 6) {
                        ForEach(categoryRules) { rule in
                            removableRuleChip(rule)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 112)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(categoryRules) { rule in
                        removableRuleChip(rule)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ambrosiaCard(radius: DesignTokens.Radius.md)
    }

    private func blockUndoBanner(_ undo: RecentBlockUndo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.slash.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Blacklisted \"\(undo.displayValue)\" (\(undo.category.singularName)).")
                    .font(.callout.weight(.semibold))
                if let impact = undo.impact {
                    Text(impactDescription(impact))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if undo.isCalculatingImpact {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Calculating affected works…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button("Undo") {
                undoRecentBlock(undo)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button {
                dismissBlockUndo()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(10)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.red.opacity(0.30), lineWidth: 1)
        )
    }

    private func impactDescription(_ impact: VisibilityRuleEngine.ImpactPreview) -> String {
        let base: String
        if impact.newlyHiddenCount == 0 {
            if impact.matchingCount == 0 {
                base = "Matches 0 works currently in your library."
            } else {
                base = "Matches \(impact.matchingCount) work(s), all already hidden or protected."
            }
        } else {
            let noun = impact.newlyHiddenCount == 1 ? "work" : "works"
            base = "Hidden \(impact.newlyHiddenCount) additional \(noun)."
        }
        if impact.protectedByInteractionCount > 0 {
            return "\(base) \(impact.protectedByInteractionCount) protected by Liked & Read Later."
        }
        return base
    }

    // MARK: - Work Overrides & Hidden Works Panes

    private var workOverridesPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ignored & Whitelisted Works")
                    .font(.title3.weight(.semibold))
                Spacer()
                Picker("Rule Type", selection: $activeRuleType) {
                    Text("Blacklist").tag(VisibilityRuleType.block)
                    Text("Whitelist").tag(VisibilityRuleType.allow)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
            }

            HStack(spacing: 8) {
                Picker("ID Type", selection: $manualWorkField) {
                    Text("Work ID").tag(VisibilityRuleField.workID)
                    Text("Calibre ID").tag(VisibilityRuleField.calibreID)
                }
                .labelsHidden()
                .frame(width: 110)

                TextField("Enter \(manualWorkField.displayName)…", text: $manualWorkValue)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManualWorkOverride()
                    }

                Button(activeRuleType == .block ? "Blacklist Work" : "Whitelist Work") {
                    addManualWorkOverride()
                }
                .buttonStyle(.borderedProminent)
                .disabled(manualWorkValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if workOverrideRules.isEmpty {
                ContentUnavailableView(
                    "No Work Overrides",
                    systemImage: "book.closed",
                    description: Text("Blacklist or whitelist individual works by AO3 Work ID or Calibre ID.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(workOverrideRules) { rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { rule.enabled },
                            set: { enabled in toggleRuleEnabled(rule, enabled: enabled) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)

                        Text(rule.ruleType.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(rule.ruleType == .block ? .red : .green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((rule.ruleType == .block ? Color.red : Color.green).opacity(0.12), in: Capsule())

                        Text("\(rule.field.displayName): \(rule.value)")
                            .font(.callout)
                            .opacity(rule.enabled ? 1.0 : 0.5)

                        Spacer()

                        Button(role: .destructive) {
                            deleteRule(rule)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
                .scrollContentBackground(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
    }

    private var hiddenWorksPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Hidden Works (\(hiddenBooks.count))")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Back to Categories") {
                    selection = .category(.additionalTags)
                }
                .controlSize(.small)
            }

            if hiddenBooks.isEmpty {
                ContentUnavailableView(
                    "No Hidden Works",
                    systemImage: "eye",
                    description: Text("Works hidden by your active blacklist rules appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(hiddenBooks) { book in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(book.displayTitle)
                                .font(.subheadline.weight(.semibold))
                            HStack(spacing: 6) {
                                Text("by \(book.displayAuthors)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let matchedRule = hiddenRuleByBookID[book.id] {
                                    Text("Matched: \(matchedRule.field.displayName) \"\(matchedRule.value)\"")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.red.opacity(0.10), in: Capsule())
                                }
                            }
                        }
                        Spacer()
                        Button("Whitelist Work") {
                            allowlistBook(book)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                }
                .scrollContentBackground(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
    }

    // MARK: - Rule Matching & Classification Helpers

    private func rules(for category: FacetBrowseCategory) -> [VisibilityRule] {
        rules.filter { rule in
            switch category {
            case .ratings:
                return rule.field == .rating
            case .warnings:
                return rule.field == .warning
            case .authors:
                return rule.field == .author
            case .series:
                return rule.field == .series
            case .titleKeywords:
                return rule.field == .title
            case .fandoms, .relationships, .characters, .additionalTags, .categories:
                guard rule.field == .tag else { return false }
                let mapped = tagCategoryMap[rule.value.lowercased()] ?? .additionalTags
                return mapped == category
            }
        }
    }

    private func existingRule(
        for value: String,
        in category: FacetBrowseCategory,
        ruleType: VisibilityRuleType
    ) -> VisibilityRule? {
        rules.first { rule in
            rule.ruleType == ruleType
                && rule.field == category.visibilityField
                && rule.value.caseInsensitiveCompare(value) == .orderedSame
        }
    }

    private func activeBadge(
        for value: String,
        in category: FacetBrowseCategory
    ) -> (label: String, tint: Color)? {
        if existingRule(for: value, in: category, ruleType: .block) != nil {
            return ("Blacklisted", .red)
        }
        if existingRule(for: value, in: category, ruleType: .allow) != nil {
            return ("Whitelisted", .green)
        }
        return nil
    }

    // MARK: - Actions

    private func dismissBlockUndo() {
        impactPreviewTask?.cancel()
        impactPreviewTask = nil
        recentBlockUndo = nil
    }

    private func handleFacetSelection(value: String, in category: FacetBrowseCategory) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existing = existingRule(for: trimmed, in: category, ruleType: activeRuleType) {
            deleteRule(existing)
            return
        }

        let matchMode = category.defaultMatchMode
        if activeRuleType == .allow {
            dismissBlockUndo()
            Task { @MainActor in
                let resolved = await resolveValue(trimmed, for: category)
                commitRule(
                    ruleType: .allow,
                    field: category.visibilityField,
                    value: resolved,
                    matchMode: matchMode
                )
            }
            return
        }

        // Instant blacklist: add optimistic pill & Undo banner immediately;
        // persist and compute impact asynchronously without gating the UI.
        impactPreviewTask?.cancel()
        impactPreviewTask = nil

        let existingRulesSnapshot = rules.filter { $0.id >= 0 }
        let token = UUID()
        let tempID = nextOptimisticRuleID
        nextOptimisticRuleID -= 1

        let optimisticRule = VisibilityRule(
            id: tempID,
            ruleType: .block,
            field: category.visibilityField,
            value: trimmed,
            matchMode: matchMode,
            createdAt: Date(),
            enabled: true
        )
        rules.insert(optimisticRule, at: 0)
        if category.visibilityField == .tag {
            tagCategoryMap[trimmed.lowercased()] = category
        }
        recentBlockUndo = RecentBlockUndo(
            token: token,
            rule: optimisticRule,
            category: category,
            displayValue: trimmed,
            isCalculatingImpact: true,
            impact: nil
        )

        Task { @MainActor in
            let resolved = await resolveValue(trimmed, for: category)
            if cancelledUndoTokens.remove(token) != nil {
                return
            }

            if resolved.caseInsensitiveCompare(trimmed) != .orderedSame,
               rules.contains(where: {
                   $0.id != tempID
                       && $0.ruleType == .block
                       && $0.field == category.visibilityField
                       && $0.value.caseInsensitiveCompare(resolved) == .orderedSame
               }) {
                rules.removeAll { $0.id == tempID }
                if recentBlockUndo?.token == token {
                    dismissBlockUndo()
                }
                return
            }

            do {
                guard let savedRule = try await session.metaDB?.addVisibilityRule(
                    ruleType: .block,
                    field: category.visibilityField,
                    value: resolved,
                    matchMode: matchMode
                ) else {
                    rules.removeAll { $0.id == tempID }
                    if recentBlockUndo?.token == token {
                        dismissBlockUndo()
                    }
                    return
                }

                if cancelledUndoTokens.remove(token) != nil {
                    try? await session.metaDB?.deleteVisibilityRule(id: savedRule.id)
                    await session.refreshVisibilityRules()
                    return
                }

                if let index = rules.firstIndex(where: { $0.id == tempID }) {
                    rules[index] = savedRule
                } else if !rules.contains(where: { $0.id == savedRule.id }) {
                    rules.insert(savedRule, at: 0)
                }
                if category.visibilityField == .tag {
                    tagCategoryMap[savedRule.value.lowercased()] = category
                }
                if recentBlockUndo?.token == token {
                    recentBlockUndo?.rule = savedRule
                    recentBlockUndo?.displayValue = savedRule.value
                }

                startImpactCalculation(
                    for: savedRule,
                    token: token,
                    existingRules: existingRulesSnapshot
                )
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                rules.removeAll { $0.id == tempID }
                if recentBlockUndo?.token == token {
                    dismissBlockUndo()
                }
                let alert = NSAlert()
                alert.messageText = "Could Not Add Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func startImpactCalculation(
        for candidate: VisibilityRule,
        token: UUID,
        existingRules: [VisibilityRule]
    ) {
        impactPreviewTask?.cancel()
        let protectedIDs = session.explicitLikedIDs.union(session.explicitReadLaterIDs)
        let keepInteracted = prefs.keepInteractedWorksVisible

        impactPreviewTask = Task { @MainActor in
            if workInputs.isEmpty {
                workInputs = await session.visibilityWorkInputs()
                guard !Task.isCancelled, recentBlockUndo?.token == token else { return }
            }
            let snapshotWorks = workInputs
            let tagExpansions = await TagExpansionResolver.visibilityTagExpansions(
                for: existingRules + [candidate],
                metaDB: session.metaDB
            )
            guard !Task.isCancelled, recentBlockUndo?.token == token else { return }

            let impact = await Task.detached(priority: .userInitiated) {
                VisibilityRuleEngine.previewImpact(
                    adding: candidate,
                    works: snapshotWorks,
                    existingRules: existingRules,
                    protectedIDs: protectedIDs,
                    keepInteractedWorksVisible: keepInteracted,
                    tagExpansions: tagExpansions
                )
            }.value
            guard !Task.isCancelled, recentBlockUndo?.token == token else { return }

            recentBlockUndo?.impact = impact
            recentBlockUndo?.isCalculatingImpact = false
        }
    }

    private func undoRecentBlock(_ undo: RecentBlockUndo) {
        if recentBlockUndo?.token == undo.token {
            dismissBlockUndo()
        }
        rules.removeAll { $0.id == undo.rule.id }
        if undo.rule.id < 0 {
            cancelledUndoTokens.insert(undo.token)
            return
        }
        Task { @MainActor in
            do {
                try await session.metaDB?.deleteVisibilityRule(id: undo.rule.id)
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Undo Blacklist Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func resolveValue(_ raw: String, for category: FacetBrowseCategory) async -> String {
        if category.visibilityField == .tag, let canonical = await session.metaDB?.canonicalTerm(for: raw) {
            return canonical
        }
        return raw
    }

    private func commitRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode
    ) {
        let tempID = nextOptimisticRuleID
        nextOptimisticRuleID -= 1
        let optimistic = VisibilityRule(
            id: tempID,
            ruleType: ruleType,
            field: field,
            value: value,
            matchMode: matchMode,
            createdAt: Date(),
            enabled: true
        )
        rules.insert(optimistic, at: 0)

        Task { @MainActor in
            do {
                if let saved = try await session.metaDB?.addVisibilityRule(
                    ruleType: ruleType,
                    field: field,
                    value: value,
                    matchMode: matchMode
                ) {
                    if let idx = rules.firstIndex(where: { $0.id == tempID }) {
                        rules[idx] = saved
                    } else if !rules.contains(where: { $0.id == saved.id }) {
                        rules.insert(saved, at: 0)
                    }
                } else {
                    rules.removeAll { $0.id == tempID }
                }
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                rules.removeAll { $0.id == tempID }
                let alert = NSAlert()
                alert.messageText = "Could Not Add Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func addManualWorkOverride() {
        let trimmed = manualWorkValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        manualWorkValue = ""
        commitRule(
            ruleType: activeRuleType,
            field: manualWorkField,
            value: trimmed,
            matchMode: .exact
        )
    }

    private func toggleRuleEnabled(_ rule: VisibilityRule, enabled: Bool) {
        let previousEnabled = rule.enabled
        if let idx = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[idx].enabled = enabled
        }
        guard rule.id >= 0 else { return }

        Task { @MainActor in
            do {
                try await session.metaDB?.setVisibilityRuleEnabled(id: rule.id, enabled: enabled)
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                if let idx = rules.firstIndex(where: { $0.id == rule.id }) {
                    rules[idx].enabled = previousEnabled
                }
                let alert = NSAlert()
                alert.messageText = "Could Not Update Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func deleteRule(_ rule: VisibilityRule) {
        if let undo = recentBlockUndo, undo.rule.id == rule.id {
            undoRecentBlock(undo)
            return
        }
        rules.removeAll { $0.id == rule.id }
        if rule.id < 0 { return }
        Task { @MainActor in
            do {
                try await session.metaDB?.deleteVisibilityRule(id: rule.id)
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Delete Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func allowlistBook(_ book: CalibreBook) {
        Task { @MainActor in
            let ao3 = (try? await session.metaDB?.ao3Metadata(for: [book.id]))?[book.id]
            let field: VisibilityRuleField = (ao3?.workID != nil) ? .workID : .calibreID
            let value = ao3?.workID ?? String(book.id)
            commitRule(ruleType: .allow, field: field, value: value, matchMode: .exact)
        }
    }

    private func importFilterExpression(_ expression: FilterExpression, as ruleType: VisibilityRuleType) {
        let result = VisibilityRuleFilterBridge.convert(expression)
        guard !result.drafts.isEmpty else {
            statusBannerMessage = result.skippedCount > 0
                ? "Skipped \(result.skippedCount) unsupported filter rule(s); only tag, author, series, rating, warning, and title rules can be imported."
                : "No filter rules to import."
            return
        }
        Task { @MainActor in
            var addedCount = 0
            for draft in result.drafts {
                do {
                    _ = try await session.metaDB?.addVisibilityRule(
                        ruleType: ruleType,
                        field: draft.field,
                        value: draft.value,
                        matchMode: draft.matchMode
                    )
                    addedCount += 1
                } catch {
                    continue
                }
            }
            await session.refreshVisibilityRules()
            await reload(refreshInputs: false)
            if result.skippedCount > 0 {
                statusBannerMessage = "Added \(addedCount) rule(s) from filter (\(result.skippedCount) unsupported rule(s) skipped)."
            } else {
                statusBannerMessage = "Added \(addedCount) rule(s) from filter."
            }
        }
    }

    private func clearAllRules() {
        let previousRules = rules
        let targetIDs = rules.filter { $0.id >= 0 }.map(\.id)
        dismissBlockUndo()
        rules = []
        guard !targetIDs.isEmpty else { return }
        Task { @MainActor in
            do {
                try await session.metaDB?.deleteVisibilityRules(ids: targetIDs)
                await session.refreshVisibilityRules()
                await reload(refreshInputs: false)
            } catch {
                rules = previousRules
                let alert = NSAlert()
                alert.messageText = "Could Not Clear Visibility Rules"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    @MainActor
    private func reload(refreshInputs: Bool) async {
        let loadedRules = await session.metaDB?.allVisibilityRules() ?? []
        let pendingOptimistic = rules.filter { $0.id < 0 }
        let loadedKeys = Set(loadedRules.map { "\($0.ruleType.rawValue)|\($0.field.rawValue)|\($0.value.lowercased())" })
        let stillPending = pendingOptimistic.filter {
            !loadedKeys.contains("\($0.ruleType.rawValue)|\($0.field.rawValue)|\($0.value.lowercased())")
        }
        rules = stillPending + loadedRules

        let tagValues = Array(Set(rules.filter { $0.field == .tag }.map(\.value)))
        if tagValues.isEmpty {
            tagCategoryMap = [:]
        } else {
            let rolesByName = await session.metaDB?.tagRoles(for: tagValues) ?? [:]
            var map = tagCategoryMap
            for tag in tagValues {
                let roles = rolesByName[tag] ?? []
                if !roles.isEmpty {
                    let priority: [AO3TagRole] = [.fandom, .relationship, .character, .category, .freeform]
                    let chosen = priority.first { roles.contains($0) } ?? .freeform
                    map[tag.lowercased()] = FacetBrowseCategory.from(tagRole: chosen)
                } else if map[tag.lowercased()] == nil {
                    map[tag.lowercased()] = .additionalTags
                }
            }
            tagCategoryMap = map
        }

        if refreshInputs || (workInputs.isEmpty && !session.cachedBlockedIDs.isEmpty) {
            workInputs = await session.visibilityWorkInputs()
        }

        let hiddenIDs = Array(session.cachedBlockedIDs)
        if hiddenIDs.isEmpty {
            hiddenBooks = []
            hiddenRuleByBookID = [:]
        } else {
            hiddenBooks = await session.library?.booksForIDs(hiddenIDs) ?? []
            if selection == .hiddenWorks {
                await refreshHiddenRuleMatches()
            } else {
                hiddenRuleByBookID = [:]
            }
        }
    }

    @MainActor
    private func refreshHiddenRuleMatches() async {
        let hiddenIDs = Array(session.cachedBlockedIDs)
        guard !hiddenIDs.isEmpty else {
            hiddenRuleByBookID = [:]
            return
        }
        if workInputs.isEmpty {
            workInputs = await session.visibilityWorkInputs()
        }
        let snapshotWorks = workInputs
        let loadedRules = rules
        let tagExpansions = await TagExpansionResolver.visibilityTagExpansions(
            for: loadedRules,
            metaDB: session.metaDB
        )
        let matched = await Task.detached(priority: .userInitiated) {
            let inputByID = Dictionary(uniqueKeysWithValues: snapshotWorks.map { ($0.calibreID, $0) })
            var result: [Int: VisibilityRule] = [:]
            for bookID in hiddenIDs {
                if let input = inputByID[bookID],
                   let rule = VisibilityRuleEngine.firstMatchingBlockRule(
                       for: input,
                       rules: loadedRules,
                       tagExpansions: tagExpansions
                   ) {
                    result[bookID] = rule
                }
            }
            return result
        }.value
        hiddenRuleByBookID = matched
    }
}
