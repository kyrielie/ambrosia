import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Documentation Tab
// ─────────────────────────────────────────────────────────────────────────────

struct DocsTab: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                docHeader

                docSection(
                    title: "Quick Search & Scoped Prefixes",
                    icon: "magnifyingglass",
                    description: "Type directly in the toolbar search field (Cmd+F). Combine multiple tokens separated by spaces."
                ) {
                    syntaxRow(syntax: "tag:Romance", description: "Matches works with the tag (or synonyms)")
                    syntaxRow(syntax: "author:Alice", description: "Matches author name")
                    syntaxRow(syntax: "title:Secret", description: "Matches title substring")
                    syntaxRow(syntax: "series:Trilogy", description: "Matches series name")
                    syntaxRow(syntax: "status:Complete", description: "Filters by status: Complete or InProgress")
                    syntaxRow(syntax: "words:>50k", description: "Filters word count: >50k, <20k, or 10k-50k")
                    syntaxRow(syntax: "tag:\"Slow Burn\"", description: "Use double quotes for multi-word phrases")
                }

                docSection(
                    title: "Tag Autocomplete & Relationships",
                    icon: "heart.circle",
                    description: "Smart suggestions for characters, fandoms, and romantic (/) or platonic (&) relationships."
                ) {
                    syntaxRow(syntax: "steve/tony", description: "Order-invariant relationship search (matches Tony Stark/Steve Rogers)")
                    syntaxRow(syntax: "holst/rans", description: "Prefix abbreviation matching (matches Adam \"Holster\" Birkholtz/Justin \"Ransom\" Oluransi)")
                    syntaxRow(syntax: "sr/ts or jb/sr", description: "Initials across slashes (matches Steve Rogers/Tony Stark, James Barnes/Steve Rogers)")
                    syntaxRow(syntax: "character/y/n", description: "Reader insert canonicalization (unifies with Character/Reader)")
                    syntaxRow(syntax: "zuko & toph", description: "Platonic relationship search with ampersand delimiter")
                    syntaxRow(syntax: "Hurt/Comfort", description: "Exact trope and freeform tags with slashes matched with high priority")
                }

                docSection(
                    title: "Precision Operators (Calibre Parity)",
                    icon: "equal.circle",
                    description: "Strict matching and regular expression evaluation powered by SQLite REGEXP."
                ) {
                    syntaxRow(syntax: "tag:=Romance", description: "Exact tag equality; avoids matching 'Romantic Comedy'")
                    syntaxRow(syntax: "title:=\"Exact Title\"", description: "Matches title exactly with case-insensitivity")
                    syntaxRow(syntax: "author:=\"Jane Doe\"", description: "Matches exact author name")
                    syntaxRow(syntax: "title:~\"^The \"", description: "Regex match: titles starting with 'The '")
                    syntaxRow(syntax: "tag:~\"^Chapter \\d+\"", description: "Regex match: matches numbered chapter tags")
                    syntaxRow(syntax: "author:~\"^[A-M]\"", description: "Regex match: authors with surname in A-M")
                    syntaxRow(syntax: "-tag:=Angst", description: "Negation: excludes works with the exact tag")
                    syntaxRow(syntax: "-author:Voldemort", description: "Negation: excludes works by this author")
                }

                docSection(
                    title: "Full-Text & Semantic Search",
                    icon: "sparkles",
                    description: "Deep content search across book body text and on-device conceptual discovery."
                ) {
                    syntaxRow(
                        syntax: "fulltext:\"secret agent\"",
                        description: "Searches body text using Calibre's FTS5 index (full-text-search.db)"
                    )
                    syntaxRow(
                        syntax: "Shift+Cmd+F",
                        description: "Opens dedicated Full-Text Search window with typographic snippet cards"
                    )
                    syntaxRow(
                        syntax: "semantic:vibe or trope",
                        description: "On-device sentence embeddings finding works by trope, mood, or narrative vibe"
                    )
                }

                docSection(
                    title: "Filter Drawer (Shift+Cmd+D)",
                    icon: "line.3.horizontal.decrease.circle",
                    description: "Visual rule builder supporting nested groups, custom boolean conjunctions (AND/OR), and advanced comparison operators."
                ) {
                    syntaxRow(syntax: "matches whole word", description: "Enforces regex word boundaries (\\b) on tags, authors, or titles")
                    syntaxRow(syntax: "matches regex", description: "Executes custom regular expressions against database fields")
                    syntaxRow(syntax: "max / min rating", description: "Evaluates AO3 rating hierarchy (General < Teen < Mature < Explicit)")
                }

                docSection(
                    title: "Keyboard Shortcuts Quick Reference",
                    icon: "command",
                    description: "Standard keyboard shortcuts available throughout the application."
                ) {
                    syntaxRow(syntax: "Cmd+F", description: "Focus library search field")
                    syntaxRow(syntax: "Shift+Cmd+F", description: "Open Search Library Body Text window")
                    syntaxRow(syntax: "Shift+Cmd+D", description: "Toggle Filter Drawer")
                    syntaxRow(syntax: "Cmd+1 / Cmd+2", description: "Switch between List view and Email view")
                    syntaxRow(syntax: "Cmd+,", description: "Open Preferences")
                    syntaxRow(syntax: "Space", description: "Toggle Quick Look / Book Info inspector")
                    syntaxRow(syntax: "Esc", description: "Dismiss search completions, filter drawer, or popover")
                }
            }
            .padding(20)
        }
    }

    private var docHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "book.pages")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ambrosia Search & Query Guide")
                    .font(.title2.weight(.bold))
                Text("A comprehensive reference for quick search syntax, precision operators, and keyboard navigation.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 6)
    }

    private func docSection<Content: View>(
        title: String,
        icon: String,
        description: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )
        }
    }

    private func syntaxRow(syntax: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(syntax)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .frame(width: 190, alignment: .leading)

            Text(description)
                .font(.callout)
                .foregroundStyle(.primary)

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(
            Divider()
                .padding(.horizontal, 8),
            alignment: .bottom
        )
    }
}
