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
            initialSize: NSSize(width: 760, height: 520),
            minSize: NSSize(width: 680, height: 460),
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
                addRule(field: .author, value: author, session: session)
            })
        }

        if let seriesName = primary.series, !seriesName.isEmpty {
            submenu.addItem(VisibilityClosureMenuItem(title: "Series: \(seriesName)") {
                addRule(field: .series, value: seriesName, session: session)
            })
        }

        if let workID = ao3Metadata?.workID, !workID.isEmpty {
            submenu.addItem(VisibilityClosureMenuItem(title: "Work ID: \(workID)") {
                addRule(field: .workID, value: workID, session: session)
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
                addRule(field: .tag, value: tag, session: session)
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

    private static func addRule(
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

// MARK: - SwiftUI View

private enum VisibilityRulesTab: String, CaseIterable, Identifiable {
    case blockRules = "Blacklist"
    case allowRules = "Whitelist"
    case hidden = "Hidden Works"

    var id: String { rawValue }
}

struct VisibilityRulesView: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared

    @State private var selectedTab: VisibilityRulesTab = .blockRules
    @State private var rules: [VisibilityRule] = []
    @State private var newField: VisibilityRuleField = .tag
    @State private var newMatchMode: VisibilityMatchMode = .exact
    @State private var newValue: String = ""
    @State private var hiddenBooks: [CalibreBook] = []

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if selectedTab == .hidden {
                hiddenWorksTab
            } else {
                rulesTab(ruleType: selectedTab == .blockRules ? .block : .allow)
            }
        }
        .frame(minWidth: 680, minHeight: 460)
        .surfaceBackground(.window, fallback: Color(nsColor: .windowBackgroundColor))
        .task {
            await reload()
        }
        .onChange(of: selectedTab) { _, _ in
            Task { await reload() }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Picker("Tab", selection: $selectedTab) {
                ForEach(VisibilityRulesTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 340)

            Spacer()

            Toggle("Hide Blacklisted", isOn: $prefs.hideBlockedBooks)
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .onChange(of: session.cachedBlockedIDs) { _, _ in
            Task { await reload() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func rulesTab(ruleType: VisibilityRuleType) -> some View {
        let filtered = rules.filter { $0.ruleType == ruleType }
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Field", selection: $newField) {
                    ForEach(VisibilityRuleField.allCases) { field in
                        Text(field.displayName).tag(field)
                    }
                }
                .labelsHidden()
                .frame(width: 110)

                Picker("Match", selection: $newMatchMode) {
                    ForEach(VisibilityMatchMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 100)

                TextField("Value (e.g. tag, author, series, or work ID)…", text: $newValue)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addNewRule(ruleType: ruleType)
                    }

                Button("Add Rule") {
                    addNewRule(ruleType: ruleType)
                }
                .buttonStyle(.borderedProminent)
                .disabled(newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView(
                    ruleType == .block ? "No Blacklist Rules" : "No Whitelist Rules",
                    systemImage: ruleType == .block ? "eye.slash" : "checkmark.shield",
                    description: Text(
                        ruleType == .block
                            ? "Add tags, authors, series, or work IDs to hide matching works."
                            : "Whitelist rules override blacklist rules to keep specific works visible."
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(filtered) { rule in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { rule.enabled },
                                set: { enabled in
                                    Task { @MainActor in
                                        do {
                                            try await session.metaDB?.setVisibilityRuleEnabled(id: rule.id, enabled: enabled)
                                            await session.refreshVisibilityRules()
                                            await reload()
                                        } catch {
                                            let alert = NSAlert()
                                            alert.messageText = "Could Not Update Visibility Rule"
                                            alert.informativeText = error.localizedDescription
                                            alert.alertStyle = .warning
                                            await WindowSheetPresenter.presentAlert(alert)
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            Text(rule.field.displayName)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14), in: Capsule())

                            Text(rule.matchMode.displayName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            Text(rule.value)
                                .font(.body)
                                .lineLimit(1)
                                .opacity(rule.enabled ? 1.0 : 0.5)

                            Spacer()

                            Button(role: .destructive) {
                                Task { @MainActor in
                                    do {
                                        try await session.metaDB?.deleteVisibilityRule(id: rule.id)
                                        await session.refreshVisibilityRules()
                                        await reload()
                                    } catch {
                                        let alert = NSAlert()
                                        alert.messageText = "Could Not Delete Visibility Rule"
                                        alert.informativeText = error.localizedDescription
                                        alert.alertStyle = .warning
                                        await WindowSheetPresenter.presentAlert(alert)
                                    }
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var hiddenWorksTab: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("Keep Liked & Read Later works visible", isOn: $prefs.keepInteractedWorksVisible)
                Spacer()
                if session.cachedBlockedProtectedCount > 0 {
                    Text("\(session.cachedBlockedProtectedCount) protected by interaction")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if hiddenBooks.isEmpty {
                ContentUnavailableView(
                    "No Hidden Works",
                    systemImage: "eye",
                    description: Text("Works hidden by your active blacklist rules appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(hiddenBooks) { book in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.displayTitle)
                                .font(.subheadline.weight(.semibold))
                            Text("by \(book.displayAuthors)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Whitelist") {
                            Task {
                                let ao3 = (try? await session.metaDB?.ao3Metadata(for: [book.id]))?[book.id]
                                let field: VisibilityRuleField = (ao3?.workID != nil) ? .workID : .calibreID
                                let value = ao3?.workID ?? String(book.id)
                                do {
                                    _ = try await session.metaDB?.addVisibilityRule(
                                        ruleType: .allow,
                                        field: field,
                                        value: value,
                                        matchMode: .exact
                                    )
                                    await session.refreshVisibilityRules()
                                    await reload()
                                } catch {
                                    let alert = NSAlert()
                                    alert.messageText = "Could Not Whitelist Work"
                                    alert.informativeText = error.localizedDescription
                                    alert.alertStyle = .warning
                                    await WindowSheetPresenter.presentAlert(alert)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func addNewRule(ruleType: VisibilityRuleType) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newValue = ""
        Task { @MainActor in
            do {
                _ = try await session.metaDB?.addVisibilityRule(
                    ruleType: ruleType,
                    field: newField,
                    value: trimmed,
                    matchMode: newMatchMode
                )
                await session.refreshVisibilityRules()
                await reload()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Add Visibility Rule"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func reload() async {
        rules = await session.metaDB?.allVisibilityRules() ?? []
        let hiddenIDs = Array(session.cachedBlockedIDs)
        if hiddenIDs.isEmpty {
            hiddenBooks = []
        } else {
            hiddenBooks = await session.library?.booksForIDs(hiddenIDs) ?? []
        }
    }
}
