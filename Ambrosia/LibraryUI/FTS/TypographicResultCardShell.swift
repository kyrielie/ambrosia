// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Shared typographic result card scaffold used by FTS and semantic passage cards.
struct TypographicResultCardShell<Badge: View, Content: View>: View {
    let book: CalibreBook
    let ao3Metadata: AO3MetadataRecord?
    let isReadLater: Bool
    let onToggleReadLater: (() -> Void)?
    let onOpenBook: () -> Void
    let onDoubleTap: () -> Void
    let onSelectInLibrary: () -> Void
    let primaryActionTitle: String?
    let onPrimaryAction: (() -> Void)?
    let copyActionTitle: String
    let onCopy: () -> Void
    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let content: () -> Content

    init(
        book: CalibreBook,
        ao3Metadata: AO3MetadataRecord?,
        isReadLater: Bool = false,
        onToggleReadLater: (() -> Void)? = nil,
        onOpenBook: @escaping () -> Void,
        onDoubleTap: (() -> Void)? = nil,
        onSelectInLibrary: @escaping () -> Void,
        primaryActionTitle: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        copyActionTitle: String,
        onCopy: @escaping () -> Void,
        @ViewBuilder badge: @escaping () -> Badge,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.book = book
        self.ao3Metadata = ao3Metadata
        self.isReadLater = isReadLater
        self.onToggleReadLater = onToggleReadLater
        self.onOpenBook = onOpenBook
        self.onDoubleTap = onDoubleTap ?? onOpenBook
        self.onSelectInLibrary = onSelectInLibrary
        self.primaryActionTitle = primaryActionTitle
        self.onPrimaryAction = onPrimaryAction
        self.copyActionTitle = copyActionTitle
        self.onCopy = onCopy
        self.badge = badge
        self.content = content
    }

    var body: some View {
        ResultCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                WorkCardHeader(book: book, onOpenBook: onOpenBook, trailing: badge)
                WorkMetadataBadgeStrip(book: book, ao3Metadata: ao3Metadata)
                content()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleTap()
        }
        .contextMenu {
            if let onToggleReadLater {
                Button(isReadLater ? "Remove from Read Later" : "Add to Read Later") {
                    onToggleReadLater()
                }
            }
            if let primaryActionTitle, let onPrimaryAction {
                Button(primaryActionTitle) {
                    onPrimaryAction()
                }
            }
            Button("Open in Reader") {
                onOpenBook()
            }
            Button("Show in Library") {
                onSelectInLibrary()
            }
            Divider()
            Button(copyActionTitle) {
                onCopy()
            }
        }
    }
}
