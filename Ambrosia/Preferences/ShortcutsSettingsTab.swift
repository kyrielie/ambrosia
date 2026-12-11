import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shortcuts Tab
// ─────────────────────────────────────────────────────────────────────────────

struct ShortcutsTab: View {
    @Bindable private var prefs = ReaderPreferences.shared
    @State private var rejectionMessages: [RebindableAction: String] = [:]
    @State private var showRestoreShortcutsConfirmation: Bool = false

    var body: some View {
        Form {
            Section {
                ForEach(RebindableAction.allCases, id: \.self) { action in
                    shortcutRow(for: action)
                }
            } header: {
                Label("Reader Shortcuts", systemImage: "keyboard").font(.headline)
            } footer: {
                Text(
                    "Click a shortcut to record a new one. Standard system and menu shortcuts "
                    + "(Cmd+C/V/X/Z, Cmd+Shift+Z, Cmd+,, Cmd+O, Cmd+W, Cmd+Q, Cmd+M, Cmd+0-3) are reserved and can't be reassigned."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults…", role: .destructive) {
                        showRestoreShortcutsConfirmation = true
                    }
                    .disabled(prefs.keyBindings == ReaderPreferences.defaultKeyBindingsForReset)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
        .confirmationDialog(
            "Restore Default Reader Shortcuts?",
            isPresented: $showRestoreShortcutsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Restore Defaults", role: .destructive) {
                prefs.resetReaderShortcutsToDefaults()
                rejectionMessages = [:]
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("All custom reader keyboard shortcuts will be reset to their defaults.")
        }
    }

    @ViewBuilder
    private func shortcutRow(for action: RebindableAction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(action.displayName)
                Spacer()
                ShortcutRecorderView(
                    currentBinding: prefs.keyBindings[action],
                    onRecord: { candidate in
                        let result = validate(candidate, for: action, against: prefs.keyBindings)
                        if result.isValid {
                            prefs.keyBindings[action] = candidate
                            rejectionMessages[action] = nil
                        } else {
                            rejectionMessages[action] = result.rejectionMessage
                        }
                    }
                )
                .fixedSize()
                .accessibilityLabel("Record shortcut for \(action.displayName)")
                .accessibilityValue(prefs.keyBindings[action]?.displayString ?? "No shortcut")
            }
            if let message = rejectionMessages[action] {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
