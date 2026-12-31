// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

// MARK: - CollectionSearchPickerView (Retained for Popover Context Menus)

struct CollectionSearchPickerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared

    private var resolvedAccent: Color {
        _ = prefs.libraryAppearanceMode
        return themeStore.resolvedAccentColor(systemColorScheme: colorScheme)
    }
    let calibreIDs: [Int]
    var onChange: (() async -> Void)?
    var onComplete: (() -> Void)?

    @Environment(LibrarySession.self) private var session
    @FocusState private var searchFocused: Bool
    @State private var collections: [CollectionRow] = []
    @State private var membership: [String: Set<Int>] = [:]
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            AmbrosiaSearchField(
                placeholder: "Search or create collection",
                text: $searchText,
                style: .plain,
                focus: $searchFocused
            )

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredCollections) { collection in
                        collectionButton(collection)
                    }

                    if let createName {
                        Button {
                            createCollection(named: createName)
                        } label: {
                            Label("Create \"\(createName)\"", systemImage: "plus")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }

                    if filteredCollections.isEmpty && createName == nil {
                        Text("No collections")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 300)
        .task { await reload() }
        .onAppear {
            Task { @MainActor in
                searchFocused = true
            }
        }
    }

    private var targetCollections: [CollectionRow] {
        collections.filter { !$0.isSystem }
    }

    private var filteredCollections: [CollectionRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return targetCollections }
        return targetCollections.filter {
            $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private var createName: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hasExact = targetCollections.contains {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return hasExact ? nil : trimmed
    }

    private func collectionButton(_ collection: CollectionRow) -> some View {
        let selected = Set(calibreIDs)
        let state = membershipState(for: membership[collection.id] ?? [], selected: selected)
        return Button {
            toggleMembership(collection)
        } label: {
            HStack {
                Text(collection.name)
                    .lineLimit(1)
                Spacer()
                if state == .all {
                    Image(systemName: "checkmark")
                        .foregroundStyle(resolvedAccent)
                } else if state == .partial {
                    Image(systemName: "minus")
                        .foregroundStyle(resolvedAccent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func reload() async {
        guard let store = session.collectionStore else { return }
        do {
            collections = try await store.collections()
            membership = try await store.membershipByCollectionID()
        } catch {
            _ = try? await session.metaDB?.maintenanceStore.logError(
                subsystem: "collections",
                operation: "reloadPicker",
                message: "Failed to reload collection picker: \(error.localizedDescription)"
            )
        }
    }

    private func toggleMembership(_ collection: CollectionRow) {
        guard let store = session.collectionStore else { return }
        let selected = Set(calibreIDs)
        let previousMembers = membership[collection.id] ?? []
        let shouldRemove = selected.isSubset(of: previousMembers)

        // Optimistically update the picker checkmark before SQLite write finishes.
        if shouldRemove {
            membership[collection.id] = previousMembers.subtracting(selected)
        } else {
            membership[collection.id] = previousMembers.union(selected)
        }

        Task {
            do {
                if shouldRemove {
                    try await store.bulkRemove(calibreIDs: calibreIDs, from: collection.id)
                } else {
                    try await store.bulkAdd(calibreIDs: calibreIDs, to: collection.id)
                }
                session.bumpCollectionVersion()
                await reload()
                await onChange?()
            } catch {
                membership[collection.id] = previousMembers
                _ = try? await session.metaDB?.maintenanceStore.logError(
                    subsystem: "collections",
                    operation: "toggleMembership",
                    message: "Failed to update collection membership: \(error.localizedDescription)"
                )
            }
        }
    }

    private func createCollection(named name: String) {
        Task {
            guard let store = session.collectionStore else { return }
            do {
                _ = try await store.createCollection(name: name, calibreIDs: calibreIDs)
                session.bumpCollectionVersion()
                searchText = ""
                await reload()
                await onChange?()
            } catch {
                _ = try? await session.metaDB?.maintenanceStore.logError(
                    subsystem: "collections",
                    operation: "createCollection",
                    message: "Failed to create collection: \(error.localizedDescription)"
                )
            }
        }
    }
}
