import SwiftUI
import AppKit

// MARK: - FilterRulePillView

struct FilterRulePillView: View {
    let rule: FilterRule
    var suggestionStore: SuggestionStore?
    let onRemove: () -> Void
    let onToggleNegation: () -> Void
    var onConvertToFirstRelationship: (() -> Void)?
    var onConvertToFirstCharacter: (() -> Void)?
    var onConvertToTag: (() -> Void)?
    var onToggleVariants: ((Bool) -> Void)?
    let onEditInDrawer: () -> Void
    let onClearAll: () -> Void

    private var tagRoles: Set<AO3TagRole> {
        guard rule.field == .tag else { return [] }
        return suggestionStore?.tagRoles(for: rule.value) ?? []
    }

    private var isNegated: Bool {
        rule.op == .notContains || rule.op == .notEquals
    }

    private var accessibilityLabelText: String {
        let state = isNegated ? ", excluded" : ""
        if rule.value.isEmpty {
            return "\(rule.displayLabel)\(state)"
        }
        return "\(rule.displayLabel) \(rule.value)\(state)"
    }

    var body: some View {
        let pillStyle = ThemePaletteStore.shared.filterPillStyle
        return HStack(spacing: 3) {
            if isNegated {
                Text("NOT")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(pillStyle == .solid ? Color.black.opacity(0.28) : Color.red.opacity(0.85))
                    .clipShape(Capsule())
            }
            Text(rule.displayLabel)
                .font(.caption2)
                .foregroundStyle(pillStyle.secondaryTextColor)
            if !rule.value.isEmpty {
                Text(rule.value)
                    .font(.caption2.bold())
                    .foregroundStyle(pillStyle.primaryTextColor)
                    .lineLimit(1)
            }
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(pillStyle.dismissIconColor(isNegated: isNegated))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove filter")
        }
        .filterPillChrome(isNegated: isNegated)
        .contextMenu {
            Button(role: .destructive) {
                onRemove()
            } label: {
                Label("Remove Filter", systemImage: "trash")
            }

            if rule.canToggleNegation {
                Button {
                    onToggleNegation()
                } label: {
                    if isNegated {
                        Label("Include This Filter", systemImage: "plus.circle")
                    } else {
                        Label("Exclude This Filter", systemImage: "minus.circle")
                    }
                }
            }

            if rule.field == .tag && (rule.op == .equals || rule.op == .notEquals) {
                if tagRoles.contains(.relationship) {
                    Button {
                        onConvertToFirstRelationship?()
                    } label: {
                        Label("Match as First-Listed Relationship", systemImage: "heart")
                    }
                }
                if tagRoles.contains(.character) {
                    Button {
                        onConvertToFirstCharacter?()
                    } label: {
                        Label("Match as First-Listed Character", systemImage: "person")
                    }
                }
            } else if rule.field == .firstRelationship || rule.field == .firstCharacter {
                Button {
                    onConvertToTag?()
                } label: {
                    Label("Match Anywhere", systemImage: "tag")
                }
                Toggle("Include Tag Variants", isOn: Binding(
                    get: { rule.usesVariants },
                    set: { onToggleVariants?($0) }
                ))
            } else if rule.field == .relationshipCount {
                Toggle("Include Tag Variants", isOn: Binding(
                    get: { rule.usesVariants },
                    set: { onToggleVariants?($0) }
                ))
            }

            if !rule.value.isEmpty {
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(rule.value, forType: .string)
                } label: {
                    Label("Copy Filter Value", systemImage: "doc.on.doc")
                }
            }

            Button {
                onEditInDrawer()
            } label: {
                Label("Edit in Filter Drawer…", systemImage: "slider.horizontal.3")
            }

            Divider()

            Button(role: .destructive) {
                onClearAll()
            } label: {
                Label("Clear All Filters", systemImage: "xmark.circle")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAction(named: "Remove Filter") {
            onRemove()
        }
    }
}

// MARK: - HiddenByRulePillView

struct HiddenByRulePillView: View {
    let count: Int
    let onReenable: () -> Void

    var body: some View {
        let pillStyle = ThemePaletteStore.shared.filterPillStyle
        return HStack(spacing: 4) {
            Image(systemName: "eye")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text("Showing \(count) Hidden by Blacklist")
                .font(.caption2.bold())
                .foregroundStyle(pillStyle.primaryTextColor)
                .lineLimit(1)
            Button {
                onReenable()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(pillStyle.dismissIconColor(isNegated: false))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide blacklisted works again")
        }
        .filterPillChrome()
    }
}

// MARK: - FullTextPillView

struct FullTextPillView: View {
    let phrase: String
    let onRemove: () -> Void

    var body: some View {
        let pillStyle = ThemePaletteStore.shared.filterPillStyle
        return HStack(spacing: 3) {
            Text("Full Text")
                .font(.caption2)
                .foregroundStyle(pillStyle.secondaryTextColor)
            Text(phrase)
                .font(.caption2.bold())
                .foregroundStyle(pillStyle.primaryTextColor)
                .lineLimit(1)
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(pillStyle.dismissIconColor(isNegated: false))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove full-text filter")
        }
        .filterPillChrome()
        .contextMenu {
            Button(role: .destructive) {
                onRemove()
            } label: {
                Label("Remove Full-Text Filter", systemImage: "trash")
            }

            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(phrase, forType: .string)
            } label: {
                Label("Copy Search Phrase", systemImage: "doc.on.doc")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Full text: \(phrase)")
        .accessibilityAction(named: "Remove Full-Text Filter") {
            onRemove()
        }
    }
}

// MARK: - PendingFullTextPillView

struct PendingFullTextPillView: View {
    let phrase: String
    let onCancel: () -> Void

    var body: some View {
        let pillStyle = ThemePaletteStore.shared.filterPillStyle
        return HStack(spacing: 3) {
            ProgressView()
                .controlSize(.mini)
            Text("Searching")
                .font(.caption2)
                .foregroundStyle(pillStyle.secondaryTextColor)
            Text(phrase)
                .font(.caption2.bold())
                .foregroundStyle(pillStyle.primaryTextColor)
                .lineLimit(1)
            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(pillStyle.dismissIconColor(isNegated: false))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel search")
        }
        .filterPillChrome()
        .contextMenu {
            Button(role: .destructive) {
                onCancel()
            } label: {
                Label("Cancel Search", systemImage: "xmark.circle")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Searching full text for \(phrase)")
        .accessibilityAction(named: "Cancel Search") {
            onCancel()
        }
    }
}

// MARK: - Shared Pill Chrome Modifier

private struct FilterPillChromeModifier: ViewModifier {
    let isNegated: Bool
    @Bindable private var themeStore = ThemePaletteStore.shared

    func body(content: Content) -> some View {
        let accent = themeStore.appAccentPalette.primaryColor
        let style = themeStore.filterPillStyle
        content
            .padding(.leading, 7)
            .padding(.trailing, 4)
            .padding(.vertical, 3)
            .background(style.fillColor(accent: accent, isNegated: isNegated))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(
                    style.borderColor(accent: accent, isNegated: isNegated),
                    lineWidth: style.borderWidth
                )
            )
            .contentShape(Capsule())
    }
}

extension View {
    func filterPillChrome(isNegated: Bool = false) -> some View {
        modifier(FilterPillChromeModifier(isNegated: isNegated))
    }
}
