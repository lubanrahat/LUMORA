//
//  DesignSystem.swift
//  LUMORA
//
//  Central visual language. Values are intentionally restrained: native
//  materials, one accent, generous spacing, and typography that follows the
//  system's semantic styles so Dynamic Type and accessibility settings work.
//

import SwiftUI
import AppKit

enum Palette {
    static let accent = Color("AccentColor")
    static let indigo = Color(red: 0.38, green: 0.44, blue: 0.98)
    static let violet = Color(red: 0.58, green: 0.40, blue: 0.96)
    static let cyan = Color(red: 0.18, green: 0.72, blue: 0.86)
    static let mint = Color(red: 0.20, green: 0.76, blue: 0.60)
    static let amber = Color(red: 0.96, green: 0.66, blue: 0.20)
    static let coral = Color(red: 0.95, green: 0.36, blue: 0.38)
    static let sky = Color(red: 0.32, green: 0.62, blue: 0.98)

    static var card: Color { Color(nsColor: .controlBackgroundColor) }
    static var window: Color { Color(nsColor: .windowBackgroundColor) }
    static var sidebar: Color { Color(nsColor: .underPageBackgroundColor) }
    static var separator: Color { Color(nsColor: .separatorColor) }
    static var secondaryText: Color { Color(nsColor: .secondaryLabelColor) }
    static var tertiaryText: Color { Color(nsColor: .tertiaryLabelColor) }
    static var fill: Color { Color(nsColor: .quaternaryLabelColor).opacity(0.12) }
    static var selection: Color { Color(nsColor: .selectedContentBackgroundColor) }
}

enum Metrics {
    static let pagePadding: CGFloat = 28
    static let sectionSpacing: CGFloat = 22
    static let cardPadding: CGFloat = 18
    static let cardRadius: CGFloat = 14
    static let controlRadius: CGFloat = 8
    static let sidebarMinWidth: CGFloat = 224
    static let contentMaxWidth: CGFloat = 1240
}

extension View {
    /// Standard elevated surface used throughout LUMORA.
    func lumoraCard(padding: CGFloat = Metrics.cardPadding) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Palette.separator.opacity(0.55), lineWidth: 0.75)
            )
    }

}

struct PageBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Palette.window, Palette.window.opacity(0.92)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

struct PrimaryActionButtonStyle: ButtonStyle {
    var tint: Color = Palette.accent
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, compact ? 6 : 9)
            .background(
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.78 : 1))
            )
            .opacity(configuration.isPressed ? 0.9 : 1)
            .contentShape(Rectangle())
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .callout.weight(.medium) : .body.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, compact ? 11 : 16)
            .padding(.vertical, compact ? 5 : 8)
            .background(
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                    .fill(Palette.fill.opacity(configuration.isPressed ? 1.6 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                    .strokeBorder(Palette.separator.opacity(0.65), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
    }
}

struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? Palette.fill : .clear)
            )
            .contentShape(Rectangle())
    }
}

/// A soft badge used for risk, status, and metadata.
struct Badge: View {
    let text: String
    var tint: Color = Palette.accent
    var filled = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(filled ? Color.white : tint)
            .background(
                Capsule(style: .continuous)
                    .fill(filled ? tint : tint.opacity(0.13))
            )
            .accessibilityLabel(text)
    }
}

struct DividerLine: View {
    var body: some View {
        Rectangle()
            .fill(Palette.separator.opacity(0.5))
            .frame(height: 0.75)
    }
}
