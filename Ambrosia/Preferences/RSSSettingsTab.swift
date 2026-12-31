import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - RSS Tab
// ─────────────────────────────────────────────────────────────────────────────

struct RSSTab: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared
    @State private var rssCollections: [(id: String, name: String)] = []

    var body: some View {
        Form {
            Section {
                Toggle("Enable Daily Story feed", isOn: $prefs.feedServerEnableDailyStory)

                Toggle("Restart automatically when I reopen this library",
                       isOn: $prefs.feedServerAutoRestart)

                Text("""
                    Starting the feed server makes your library reachable by \
                    any device on your local network. Feeds are \
                    unauthenticated — anyone on the network who knows or \
                    guesses a feed URL can read it. The restart option above \
                    takes effect next time you start the server.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if rssCollections.isEmpty {
                    Text(rssCollections.isEmpty && LibraryRouter.shared.session?.isOpen == true
                            ? "No collections in the current library."
                            : "Open a library to configure per-collection publishing.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Excluded collections are not served or listed in OPML:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(rssCollections, id: \.id) { col in
                        Toggle(col.name, isOn: Binding(
                            get: { !prefs.feedServerExcludedCollectionIDs.contains(col.id) },
                            set: { enabled in
                                if enabled {
                                    prefs.feedServerExcludedCollectionIDs.remove(col.id)
                                } else {
                                    prefs.feedServerExcludedCollectionIDs.insert(col.id)
                                }
                            }
                        ))
                    }
                }
            } header: {
                Label("RSS Feeds", systemImage: "dot.radiowaves.left.and.right").font(.headline)
            } footer: {
                Text("Daily Story serves one random book per day. Excluded collections return 404 to feed readers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
        .onAppear {
            loadRSSCollections()
        }
        .onChange(of: session.activePath) { _, _ in
            loadRSSCollections()
        }
    }

    private func loadRSSCollections() {
        guard let store = session.collectionStore else {
            rssCollections = []
            return
        }
        Task { @MainActor in
            let rows = (try? await store.collections()) ?? []
            rssCollections = rows.map { ($0.id, $0.name) }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
