import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Library Tab
// ─────────────────────────────────────────────────────────────────────────────

struct LibraryTab: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared

    var body: some View {
        Form {
            Section {
                Toggle("Hide Fanworks tag pill", isOn: $prefs.hideFanworksTagPill)
                Toggle("Show AO3 books only", isOn: $prefs.hideNonAO3PublisherBooks)
                Toggle("Hide anthology/merged books", isOn: $prefs.hideAnthologyBooks)
                Toggle("Deduplicate books", isOn: $prefs.hideDuplicateBooks)
                Toggle("Show collection pills in email view", isOn: $prefs.emailPillsShowCollections)
            } header: {
                Label("Library Rows", systemImage: "list.bullet.rectangle").font(.headline)
            } footer: {
                Text(
                    "AO3-only mode keeps books whose publisher is exactly Archive of Our Own. " +
                    "\"Hide anthology/merged books\" hides books whose description was written by " +
                    "Calibre's EPUB-merge plugin (starts with \"Anthology containing:\"). " +
                    "\"Deduplicate books\" hides stale copies: when a Calibre duplicate of the same " +
                    "AO3 work exists, keeps only the more recently updated copy (or an arbitrary " +
                    "one if update dates match) and hides the rest from the library, search, " +
                    "series grouping, and feeds. Collection pills apply to email view rows."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Group series", isOn: $prefs.groupBySeries)
            } header: {
                Label("Series", systemImage: "link").font(.headline)
            } footer: {
                Text("Collapses multi-work series into one library row and hides member books already represented by the series.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show skipped books", isOn: $prefs.showSkippedCollection)
            } header: {
                Label("Skipped Books", systemImage: "eye.slash").font(.headline)
            } footer: {
                Text("When off, skipped books are hidden from the library and the Skipped collection is hidden from collection pickers and menus.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Default searches to relevance descending", isOn: $prefs.defaultSearchSortToRelevance)
            } header: {
                Label("Search & Sorting", systemImage: "arrow.up.arrow.down.circle").font(.headline)
            } footer: {
                Text(
                    "When enabled, performing a search automatically sorts results by relevance descending " +
                    "(highest match score first) and restores your previous sort order when the search is cleared."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Hide blacklisted works", isOn: $prefs.hideBlockedBooks)
                    .onChange(of: prefs.hideBlockedBooks) { _, _ in
                        session.bumpVisibilityVersion()
                    }
                Toggle("Keep Liked & Read Later works visible", isOn: $prefs.keepInteractedWorksVisible)
                    .onChange(of: prefs.keepInteractedWorksVisible) { _, _ in
                        Task { await session.refreshVisibilityRules() }
                    }
                HStack {
                    Text("Manage blacklist and whitelist rules for tags, authors, series, and works.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Visibility Rules…") {
                        VisibilityRulesWindowController.show(session: session)
                    }
                    .controlSize(.small)
                }
            } header: {
                Label("Visibility Rules", systemImage: "eye.slash").font(.headline)
            }

            Section {
                HStack {
                    Text("Verify duplicate works, track stale WIPs, and inspect series gaps & sequels.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Library Health & File Management…") {
                        LibraryHealthWindowController.show(tab: .duplicates)
                    }
                    .controlSize(.small)
                }
            } header: {
                Label("Library Health & Maintenance", systemImage: "heart.text.square").font(.headline)
            }

            Section {
                HStack {
                    Text("Export Mode")
                    Spacer()
                    Text("Direct Copy (Archival EPUB)")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)

                Button("Export EPUBs…") {
                    AppDelegate.shared?.libraryWindowController?.triggerEPUBExport()
                }
                .controlSize(.small)
            } header: {
                Label("EPUB Export", systemImage: "square.and.arrow.up").font(.headline)
            } footer: {
                Text(
                    "Directly copies original EPUBs 1:1 preserving series organization and metadata. " +
                    "To normalize exported EPUBs into modern EPUB 3 packages conforming to the epub-otwarchive specification, " +
                    "use the scripts/modernize_epubs.py command-line tool."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            // ── Reset ─────────────────────────────────────────────────────
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults", role: .destructive) {
                        confirmResetLibraryDefaults()
                    }
                    .disabled(prefs.isLibraryCustomized == false)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
    }

    private func confirmResetLibraryDefaults() {
        let alert = NSAlert()
        alert.messageText = "Restore Library Defaults?"
        alert.informativeText = "Library visibility and row settings will be reset. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        prefs.resetLibraryToDefaults()
    }
}

// ─────────────────────────────────────────────────────────────────────────────
