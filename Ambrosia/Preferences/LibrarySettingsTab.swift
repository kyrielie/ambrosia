import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Library Tab

struct LibraryTab: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared

    var body: some View {
        Form {
            Section {
                Toggle("Show AO3 books only", isOn: $prefs.hideNonAO3PublisherBooks)
                Toggle("Hide anthology/merged books", isOn: $prefs.hideAnthologyBooks)
                Toggle("Deduplicate books", isOn: $prefs.hideDuplicateBooks)
                Toggle("Show collection pills in email view", isOn: $prefs.emailPillsShowCollections)
            } header: {
                Label("Filtering & Deduplication", systemImage: "line.3.horizontal.decrease.circle").font(.headline)
            }

            Section {
                Toggle("Group series", isOn: $prefs.groupBySeries)
                Toggle("Show skipped books", isOn: $prefs.showSkippedCollection)
                Toggle("Default searches to relevance descending", isOn: $prefs.defaultSearchSortToRelevance)
            } header: {
                Label("Grouping & Sorting", systemImage: "arrow.up.arrow.down.circle").font(.headline)
            }

            Section {
                Toggle("Hide blacklisted works", isOn: $prefs.hideBlockedBooks)
                Toggle("Keep Liked & Read Later works visible", isOn: $prefs.keepInteractedWorksVisible)
                HStack {
                    Text("Blacklist & Whitelist")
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
                    Text("Duplicates, Stale WIPs & Series Gaps")
                    Spacer()
                    Button("Open Library Health…") {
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
            }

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
        alert.informativeText = "Library visibility and filtering settings will be reset. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            prefs.resetLibraryToDefaults()
        }
    }
}
