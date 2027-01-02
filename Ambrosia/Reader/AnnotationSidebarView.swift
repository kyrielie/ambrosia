import SwiftUI

// MARK: - AnnotationSidebarView
//
// Replaces BookmarkSidebarView. Lists all Annotations for the current book.
// Hosted in an NSPanel opened/closed by ReaderViewController (⌘B).
//
// Both point annotations (old bookmarks: startChar == endChar) and ranged
// annotations (highlights) are shown sorted by (spineIndex, startChar).

struct AnnotationSidebarView: View {

    let annotations: [Annotation]
    let onJump: (Annotation) -> Void
    let onDelete: (UUID) -> Void
    private let sortedAnnotations: [Annotation]

    @State private var filterQuery = ""

    init(
        annotations: [Annotation],
        onJump: @escaping (Annotation) -> Void,
        onDelete: @escaping (UUID) -> Void
    ) {
        self.annotations = annotations
        self.onJump = onJump
        self.onDelete = onDelete
        self.sortedAnnotations = annotations.sorted {
            if $0.spineIndex != $1.spineIndex { return $0.spineIndex < $1.spineIndex }
            return $0.startChar < $1.startChar
        }
    }

    private var sorted: [Annotation] {
        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sortedAnnotations }
        return sortedAnnotations.filter {
            $0.selectedText.localizedCaseInsensitiveContains(trimmed)
                || ($0.note?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private var bookmarkShortcutHint: String {
        ReaderHostContext.defaultPreferences.keyBindings[.addAnnotation]?.displayString ?? "⌘D"
    }

    var body: some View {
        let items = sorted
        VStack(spacing: 0) {

            // Header
            HStack {
                Image(systemName: "highlighter")
                    .foregroundStyle(.secondary)
                Text("Annotations")
                    .font(.headline)
                Spacer()
                Text("\(items.count)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if !annotations.isEmpty {
                AmbrosiaSearchField(
                    placeholder: "Filter annotations…",
                    text: $filterQuery,
                    scope: .reader
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            Divider()

            if items.isEmpty {
                ContentUnavailableView {
                    Label(
                        filterQuery.isEmpty ? "No annotations yet" : "No matching annotations",
                        systemImage: "bookmark"
                    )
                } description: {
                    if filterQuery.isEmpty {
                        Text("Press \(bookmarkShortcutHint) to bookmark.\nSelect text and right-click to highlight.")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { annotation in
                        AnnotationRow(
                            annotation: annotation,
                            onJump: onJump,
                            onDelete: onDelete
                        )
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(minWidth: 220, maxWidth: .infinity)
        .ambrosiaWindowStyling(role: .sidebar, fallback: Color(nsColor: .windowBackgroundColor), scope: .reader)
    }
}

// MARK: - AnnotationRow

private struct AnnotationRow: View {

    let annotation: Annotation
    let onJump: (Annotation) -> Void
    let onDelete: (UUID) -> Void

    @State private var showDeleteConfirmation: Bool = false

    private var symbolName: String {
        annotation.isPointAnnotation ? "bookmark.fill" : "highlighter"
    }

    private var accentColor: Color {
        ReaderHostContext.defaultPreferences.highlightPalette.swiftUIColor(
            for: annotation.colorKey,
            isDark: ReaderHostContext.defaultPreferences.effectiveIsDark
        )
    }

    private var previewText: String {
        if annotation.isPointAnnotation {
            let trimmed = (annotation.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Bookmark" : trimmed
        }
        let text = annotation.selectedText
        return text.isEmpty ? "Highlight" : String(text.prefix(60))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                onJump(annotation)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbolName)
                        .foregroundStyle(accentColor)
                        .font(.caption)
                        .padding(.top, 3)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(previewText)
                            .font(.caption)
                            .lineLimit(3)
                            .foregroundStyle(.primary)

                        if !annotation.isPointAnnotation, let note = annotation.note, !note.isEmpty {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .italic()
                        }

                        Text(annotation.createdDate.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                let hasNote = !(annotation.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if hasNote {
                    showDeleteConfirmation = true
                } else {
                    onDelete(annotation.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove annotation")
            .accessibilityLabel("Remove annotation")
            .confirmationDialog(
                "Delete Annotation?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    onDelete(annotation.id)
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This annotation includes a written note. Deleting it cannot be undone.")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(0.04))
        )
    }
}
