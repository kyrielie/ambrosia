import SwiftUI

// MARK: - RSSPublishWarningView
//
// Shown before the RSS server starts (or before re-publishing all collection
// feeds). Two choices: Publish (start server, show ManageFeedsView) or Cancel.
// No target picker — publishing is all-or-nothing for collections.

struct RSSPublishWarningView: View {
    let onPublish: () -> Void
    let onCancel: () -> Void

    @Bindable private var prefs = ReaderPreferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Start RSS Feed Server?")
                .font(.headline)

            Text("""
                The feed server runs a local HTTP server on this Mac while \
                Ambrosia is open. Feeds are unauthenticated: anyone on your \
                local network who knows or guesses a feed URL can read it, \
                not just people you've shared a link with.

                All collections will be published as live feeds that update \
                immediately whenever collection membership changes. You can \
                exclude specific collections in Settings ▸ Data after \
                starting the server.

                Feed URLs are tied to this Mac's current local network address. \
                They may stop working if you change networks or restart the server.
                """)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Restart automatically when I reopen this library",
                   isOn: $prefs.feedServerAutoRestart)
                .font(.callout)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Start Server", action: onPublish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .preventInitialButtonFocus()
    }
}

// MARK: - ManageFeedsView
//
// Shown while the server is running. Presents a picker of all feed URLs with
// a visible, selectable URL string and a Copy button. Also allows publishing
// a frozen current-search snapshot, exporting OPML, and stopping the server.

struct ManageFeedsView: View {

    enum FeedTarget: Hashable {
        case currentSearch
        case collection(id: String, name: String)
        case dailyStory
        case opdsCatalog
        case nectarBulkZip

        var displayName: String {
            switch self {
            case .currentSearch:           return "Current Search (snapshot)"
            case .collection(_, let name): return name
            case .dailyStory:              return "Daily Story"
            case .opdsCatalog:             return "OPDS 1.2 Catalog (E-Readers)"
            case .nectarBulkZip:           return "Bulk Transfer for Nectar (.zip)"
            }
        }
    }

    enum FeedURLMode: String, CaseIterable, Identifiable {
        case nectarSummary = "Nectar Summary (Fast)"
        case fullRSS = "Full Offline (RSS)"
        case metadataLinksOnly = "Metadata & Links Only"

        var id: String { rawValue }
    }

    let collections: [(id: String, name: String)]
    let baseURL: String
    let hasSearchSnapshot: Bool
    let initialSnapshotLabel: String?
    let onPublishSearch: () -> Void
    /// Passed the OPML share button's own `NSView` so the caller can anchor
    /// `NSSharingServicePicker` directly to it — anchoring to the sheet's
    /// content view (the previous approach) positioned the popover at the
    /// sheet's corner rather than over the button.
    let onExportOPML: (NSView) -> Void
    let onSaveOPML: () -> Void
    let onStopServer: () -> Void
    let onDone: () -> Void

    @Bindable private var prefs = ReaderPreferences.shared
    @State private var selected: FeedTarget = .currentSearch
    @State private var urlMode: FeedURLMode = .nectarSummary
    @State private var copyConfirmation: Bool = false
    @State private var publishConfirmation: Bool = false
    @State private var showStopServerConfirmation: Bool = false
    @State private var snapshotLabel: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(collections: [(id: String, name: String)],
         baseURL: String,
         hasSearchSnapshot: Bool,
         snapshotLabel: String?,
         onPublishSearch: @escaping () -> Void,
         onExportOPML: @escaping (NSView) -> Void,
         onSaveOPML: @escaping () -> Void,
         onStopServer: @escaping () -> Void,
         onDone: @escaping () -> Void) {
        self.collections = collections
        self.baseURL = baseURL
        self.hasSearchSnapshot = hasSearchSnapshot
        self.initialSnapshotLabel = snapshotLabel
        self.onPublishSearch = onPublishSearch
        self.onExportOPML = onExportOPML
        self.onSaveOPML = onSaveOPML
        self.onStopServer = onStopServer
        self.onDone = onDone
        _snapshotLabel = State(initialValue: snapshotLabel)
    }

    private var availableTargets: [FeedTarget] {
        var targets: [FeedTarget] = [.currentSearch]
        targets += collections.map { FeedTarget.collection(id: $0.id, name: $0.name) }
        if prefs.feedServerEnableDailyStory {
            targets.append(.dailyStory)
        }
        targets.append(.opdsCatalog)
        targets.append(.nectarBulkZip)
        return targets
    }

    private func feedURL(for target: FeedTarget) -> String {
        switch target {
        case .opdsCatalog:
            return "\(baseURL)/opds"
        case .nectarBulkZip:
            return "\(baseURL)/export/nectar-backup.zip"
        case .currentSearch:
            return formattedFeedURL(path: "/feed/search")
        case .collection(let id, _):
            return formattedFeedURL(path: "/feed/collection/\(id)")
        case .dailyStory:
            return formattedFeedURL(path: "/feed/random-daily")
        }
    }

    private func formattedFeedURL(path: String) -> String {
        switch urlMode {
        case .nectarSummary:
            return "\(baseURL)\(path).json?mode=summary"
        case .fullRSS:
            return "\(baseURL)\(path).xml"
        case .metadataLinksOnly:
            return "\(baseURL)\(path).json?mode=summary&include_content_url=false"
        }
    }

    private var selectedURL: String { feedURL(for: selected) }

    private var isExcluded: Bool {
        if case .collection(let id, _) = selected {
            return prefs.feedServerExcludedCollectionIDs.contains(id)
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Manage Feeds")
                .font(.headline)

            // Feed picker
            Picker("Feed", selection: $selected) {
                ForEach(availableTargets, id: \.self) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .labelsHidden()

            if selected != .opdsCatalog && selected != .nectarBulkZip {
                Picker("Mode", selection: $urlMode) {
                    ForEach(FeedURLMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            // Excluded warning
            if isExcluded {
                Label("This collection is excluded from publishing. Enable it in Settings ▸ Data.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // URL display + copy
            HStack(spacing: 8) {
                Text(selectedURL)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(isExcluded ? .secondary : .primary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer()
                Button(copyConfirmation ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selectedURL, forType: .string)
                    if reduceMotion {
                        copyConfirmation = true
                    } else {
                        withAnimation { copyConfirmation = true }
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1500))
                        if reduceMotion {
                            copyConfirmation = false
                        } else {
                            withAnimation { copyConfirmation = false }
                        }
                    }
                }
                .disabled(isExcluded)
            }
            .padding(8)
            .surfaceBackground(.card, fallback: Color(NSColor.controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm, style: .continuous))

            // Publish Search action (only relevant for the search target)
            if case .currentSearch = selected {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Button("Publish Current Search") {
                            onPublishSearch()
                            publishConfirmation = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(2))
                                publishConfirmation = false
                            }
                        }
                        if publishConfirmation {
                            Label("Published", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    if let label = snapshotLabel {
                        Text("Last snapshot: \"\(label)\"")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No snapshot published yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            // Footer actions
            HStack {
                Button("Stop Server…", role: .destructive) {
                    showStopServerConfirmation = true
                }
                Button("Save OPML…") {
                    onSaveOPML()
                }
                OPMLShareAnchorButton(title: "Share OPML…", action: onExportOPML)
                Spacer()
                Button("Done", action: onDone)
            }
        }
        .padding(20)
        .frame(width: 460)
        .preventInitialButtonFocus()
        .confirmationDialog(
            "Stop RSS Feed Server?",
            isPresented: $showStopServerConfirmation,
            titleVisibility: .visible
        ) {
            Button("Stop Server", role: .destructive) {
                onStopServer()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Local RSS feed URLs will become unreachable until you start the server again.")
        }
    }
}

/// A push button that hands its own `NSButton` instance back to `action`,
/// instead of firing a plain no-argument closure. Needed specifically for
/// the OPML share button: `NSSharingServicePicker` must be anchored
/// (`show(relativeTo:of:preferredEdge:)`) to the *button that was clicked*
/// to render in the right place — anchoring to an ancestor container (e.g.
/// the sheet's content view, or `.zero` in that view's coordinate space)
/// positions the popover at that container's corner rather than over the
/// button. A plain SwiftUI `Button` has no way to expose the underlying
/// `NSView` it's backed by, so this wraps a real `NSButton` via
/// `NSViewRepresentable` to get a stable, correctly-positioned anchor.
private struct OPMLShareAnchorButton: NSViewRepresentable {
    let title: String
    let action: (NSView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.fire(_:)))
        button.bezelStyle = .rounded
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        nsView.title = title
        context.coordinator.action = action
    }

    final class Coordinator: NSObject {
        var action: (NSView) -> Void
        weak var button: NSButton?

        init(action: @escaping (NSView) -> Void) {
            self.action = action
        }

        @objc func fire(_ sender: NSButton) {
            action(sender)
        }
    }
}
