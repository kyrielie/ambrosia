// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - Shared Custom Search Field

enum AmbrosiaSearchFieldStyle: Sendable {
    /// Rounded card surface with hairline border for standard sidebars, FTS, and facet browsing.
    case bordered
    /// Compact caption-sized rounded surface for dense filter popups.
    case compact
    /// Borderless input for popovers that sit directly above a Divider.
    case plain
}

/// Shared custom SwiftUI search field used across LibraryUI and Reader sidebars.
/// Preserves the focus-ring-free HStack style while centralizing Escape-to-clear,
/// clear-button accessibility, palette scoping, and optional focus/submit/clear hooks.
struct AmbrosiaSearchField: View {
    let placeholder: String
    @Binding var text: String
    var style: AmbrosiaSearchFieldStyle = .bordered
    var scope: AmbrosiaAppearanceScope = .library
    var focus: FocusState<Bool>.Binding?
    var onSubmit: (() -> Void)?
    var onClear: (() -> Void)?

    private var iconFont: Font {
        switch style {
        case .bordered: return .caption
        case .compact:  return .caption2
        case .plain:    return .body
        }
    }

    private var textFont: Font {
        switch style {
        case .bordered: return .callout
        case .compact:  return .caption
        case .plain:    return .body
        }
    }

    private var spacing: CGFloat {
        style == .compact ? 4 : 6
    }

    private func performClear() {
        text = ""
        onClear?()
    }

    @ViewBuilder
    private var textField: some View {
        let base = TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(textFont)
            .onSubmit {
                onSubmit?()
            }
            .onKeyPress(.escape) {
                guard !text.isEmpty else { return .ignored }
                performClear()
                return .handled
            }

        if let focus {
            base.focused(focus)
        } else {
            base
        }
    }

    var body: some View {
        let row = HStack(spacing: spacing) {
            Image(systemName: "magnifyingglass")
                .font(iconFont)
                .foregroundStyle(.secondary)

            textField

            if !text.isEmpty {
                Button {
                    performClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(iconFont)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }

        switch style {
        case .bordered:
            row
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .surfaceBackground(.card, fallback: Color(nsColor: .controlBackgroundColor), scope: scope)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
        case .compact:
            row
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .surfaceBackground(.card, fallback: Color(nsColor: .controlBackgroundColor), scope: scope)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.xs))
        case .plain:
            row
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
    }
}
