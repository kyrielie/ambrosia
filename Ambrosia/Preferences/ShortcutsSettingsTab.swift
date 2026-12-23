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
            ForEach(ShortcutSection.allCases) { section in
                Section {
                    ForEach(section.actions, id: \.self) { action in
                        shortcutRow(for: action)
                    }
                } header: {
                    Label(section.title, systemImage: section.systemImage).font(.headline)
                } footer: {
                    if section == .view {
                        Text(
                            "Click a shortcut to record a new one, or click Clear to unbind it. "
                            + "Standard system and app shortcuts (Cmd+C/V/X/Z, Cmd+Shift+Z, Cmd+,, "
                            + "Cmd+O, Cmd+W, Cmd+Q, Cmd+M) are reserved and can't be reassigned."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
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
            "Restore Default Shortcuts?",
            isPresented: $showRestoreShortcutsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Restore Defaults", role: .destructive) {
                prefs.resetReaderShortcutsToDefaults()
                rejectionMessages = [:]
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("All custom keyboard shortcuts will be reset to their defaults.")
        }
    }

    @ViewBuilder
    private func shortcutRow(for action: RebindableAction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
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

                if prefs.keyBindings[action] != nil {
                    Button {
                        prefs.keyBindings.removeValue(forKey: action)
                        rejectionMessages[action] = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear shortcut")
                    .accessibilityLabel("Clear shortcut for \(action.displayName)")
                }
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
