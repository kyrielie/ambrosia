import SwiftUI
import AppKit

// MARK: - FTS Typographic Card View (Track 1 / Option B)

/// A typographic search result card displaying high-signal AO3 metadata badges
/// and up to 5 passage snippets with highlighted search terms.
struct FTSTypographicCardView: View {
    let book: CalibreBook
    let ao3Metadata: AO3MetadataRecord?
    let result: FTSMultiSnippetResult?
    let isLoadingSnippets: Bool
    var isReadLater: Bool = false
    var onToggleReadLater: (() -> Void)?
    let onOpen: () -> Void
    let onSelectInLibrary: () -> Void
    let onJumpToSnippet: (FTSOccurrenceSnippet) -> Void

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
                WorkCardHeader(book: book, onOpenBook: onOpen) {
                    if let result {
                        matchCountBadge(count: result.totalOccurrences)
                    } else if isLoadingSnippets {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                WorkMetadataBadgeStrip(book: book, ao3Metadata: ao3Metadata)
                snippetsSection
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpen()
        }
        .contextMenu {
            if let onToggleReadLater {
                Button(isReadLater ? "Remove from Read Later" : "Add to Read Later") {
                    onToggleReadLater()
                }
            }
            Button("Open in Reader") {
                onOpen()
            }
            Button("Show in Library") {
                onSelectInLibrary()
            }
            Divider()
            Button("Copy Passages") {
                copyExcerpts()
            }
        }
    }

    // MARK: - Match Count Badge

    private func matchCountBadge(count: Int) -> some View {
        let label = count == 1 ? "1 match" : "\(count) matches"
        return Text(label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(accentColor.opacity(0.12))
            )
            .foregroundColor(accentColor)
    }

    // MARK: - Snippets Section

    @ViewBuilder
    private var snippetsSection: some View {
        if isLoadingSnippets && result == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Searching book text…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        } else if let result, !result.snippets.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(result.snippets) { snippet in
                    snippetRow(snippet)
                }
            }
            .padding(.vertical, 2)
        } else {
            Text("No text passages found.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.vertical, 2)
        }
    }

    private func snippetRow(_ snippet: FTSOccurrenceSnippet) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Snippet text with highlighted terms
            Text(Self.makeAttributedString(from: snippet.text, highlightColor: accentColor))
                .font(.callout)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            // Jump button
            Button {
                onJumpToSnippet(snippet)
            } label: {
                HStack(spacing: 3) {
                    Text("Jump")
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

    // MARK: - Helpers

    /// Formats snippets with title and author attribution and writes to the pasteboard.
    private func copyExcerpts() {
        guard let result, !result.snippets.isEmpty else { return }
        var lines: [String] = []
        lines.append("\(book.displayTitle) by \(book.displayAuthors)")
        if let series = book.displaySeries {
            lines.append("Series: \(series)")
        }
        lines.append("")

        for (index, snippet) in result.snippets.enumerated() {
            let cleanText = snippet.text.replacingOccurrences(of: "\u{1D}", with: "")
            let pct = Self.formattedPercent(snippet.approximatePercent)
            lines.append("[\(index + 1)] [\(pct)%] \"\(cleanText)\"")
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }

    /// Formats a `0.0...1.0` progress fraction as an integer percentage (`0...100`).
    static func formattedPercent(_ approximatePercent: Double) -> Int {
        Int((approximatePercent * 100.0).rounded())
    }

    /// Converts snippet text containing `\u{1D}` highlight delimiters into an `AttributedString`
    /// where matched terms are bolded and highlighted with the accent color.
    static func makeAttributedString(from text: String, highlightColor: Color = .accentColor) -> AttributedString {
        var attributed = AttributedString()
        let parts = text.components(separatedBy: "\u{1D}")
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty else { continue }
            var sub = AttributedString(part)
            if index % 2 == 1 {
                sub.inlinePresentationIntent = .stronglyEmphasized
                sub.foregroundColor = highlightColor
            }
            attributed.append(sub)
        }
        return attributed
    }
}
