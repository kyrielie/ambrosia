// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - Passage Typographic Card View

/// A specialized typographic result card for semantic passage search.
/// Displays similarity confidence, AO3 metadata, and streamed paragraph context.
struct PassageTypographicCardView: View {
    let book: CalibreBook
    let ao3Metadata: AO3MetadataRecord?
    let passage: SemanticPassageMatch
    var isReadLater: Bool = false
    var onToggleReadLater: (() -> Void)?
    let onOpenBook: () -> Void
    let onSelectInLibrary: () -> Void
    let onJumpToPassage: (SemanticPassageMatch) -> Void

    @Environment(\.resultCardStyle) private var cardStyle

    private var accentColor: Color {
        cardStyle?.accent ?? .accentColor
    }

    private var snippetBackground: Color {
        cardStyle?.snippetFill ?? Color(nsColor: .textBackgroundColor).opacity(0.6)
    }

    var body: some View {
        ResultCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                WorkCardHeader(book: book, onOpenBook: onOpenBook) {
                    similarityBadge(percentage: passage.similarityPercentage)
                }
                WorkMetadataBadgeStrip(book: book, ao3Metadata: ao3Metadata)
                passageSnippetSection
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onJumpToPassage(passage)
        }
        .contextMenu {
            if let onToggleReadLater {
                Button(isReadLater ? "Remove from Read Later" : "Add to Read Later") {
                    onToggleReadLater()
                }
            }
            Button("Jump to Scene") {
                onJumpToPassage(passage)
            }
            Button("Open in Reader") {
                onOpenBook()
            }
            Button("Show in Library") {
                onSelectInLibrary()
            }
            Divider()
            Button("Copy Scene Excerpt") {
                copySceneExcerpt()
            }
        }
    }

    // MARK: - Similarity Badge

    private func similarityBadge(percentage: Int) -> some View {
        let label = "\(percentage)% Match"
        let badgeColor: Color = percentage >= 85 ? .green : (percentage >= 70 ? accentColor : .secondary)

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(badgeColor.opacity(0.14))
            )
            .foregroundColor(badgeColor)
    }

    // MARK: - Passage Snippet Section

    private var passageSnippetSection: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let text = passage.extractedText, !text.isEmpty {
                    Text(text)
                        .font(.callout)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else {
                    HStack(spacing: 6) {
                        Text(passage.anchorPhrase)
                            .font(.callout.italic())
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                        if passage.isLoadingText {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            }

            Button {
                onJumpToPassage(passage)
            } label: {
                HStack(spacing: 3) {
                    Text("Jump to Scene")
                    Image(systemName: "arrow.up.forward.app")
                }
                .font(.caption2.weight(.medium))
            }
            .buttonStyle(.borderless)
            .foregroundColor(accentColor)
            .padding(.top, 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(snippetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
    }

    private func copySceneExcerpt() {
        var lines: [String] = []
        lines.append("\(book.displayTitle) by \(book.displayAuthors)")
        if let series = book.displaySeries {
            lines.append("Series: \(series)")
        }
        lines.append("Match: \(passage.similarityPercentage)%")
        lines.append("")
        let content = passage.extractedText ?? passage.anchorPhrase
        lines.append("\"\(content)\"")

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
