import SwiftUI

/// The forVEX button. One primary per screen.
public struct CoreButton: View {
    public enum Role: Sendable {
        /// Dark label on the accent: about 7:1, where white would reach about 2.9:1.
        case primary
        case secondary
        case quiet
        /// Deletes or erases something. Red text on a quiet red wash.
        case destructive
    }

    private let title: String
    private let systemImage: String?
    private let role: Role
    private let expands: Bool
    private let isLoading: Bool
    private let identifier: String?
    private let action: () -> Void

    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    public init(
        title: String,
        systemImage: String? = nil,
        role: Role = .primary,
        expands: Bool = false,
        isLoading: Bool = false,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.expands = expands
        self.isLoading = isLoading
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Group {
                    if let systemImage {
                        Label(title, systemImage: systemImage)
                    } else {
                        Text(title)
                    }
                }
                .coreFont(15, .semibold)
                .opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView().tint(foreground)
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: expands ? .infinity : nil)
            .frame(minHeight: CoreTap.minimum)
            .padding(.horizontal, 16)
            .background(background, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: hasBorder ? 1 : 0))
            .contentShape(shape)
        }
        .buttonStyle(CorePressableStyle())
        .disabled(isLoading)
        .modifier(OptionalIdentifier(identifier: identifier))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CoreRadius.button, style: .continuous)
    }

    private var colors: CoreButtonColors {
        CoreButtonColors(role: role, isEnabled: isEnabled, palette: palette)
    }
    private var foreground: Color { colors.foreground }
    private var background: Color { colors.background }
    private var hasBorder: Bool { colors.hasBorder }
    private var border: Color { colors.border }
}

/// `CoreButton`'s look as a button style, for controls that aren't a plain `Button`:
/// `ShareLink`, `PhotosPicker`, a `Menu` label, or a button with a custom label.
public struct CoreButtonStyle: ButtonStyle {
    private let role: CoreButton.Role
    private let expands: Bool

    public init(_ role: CoreButton.Role = .primary, expands: Bool = false) {
        self.role = role
        self.expands = expands
    }

    public func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, role: role, expands: expands)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let role: CoreButton.Role
        let expands: Bool
        @Environment(\.corePalette) private var palette
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let colors = CoreButtonColors(role: role, isEnabled: isEnabled, palette: palette)
            let shape = RoundedRectangle(cornerRadius: CoreRadius.button, style: .continuous)
            configuration.label
                .coreFont(15, .semibold)
                .foregroundStyle(colors.foreground)
                .frame(maxWidth: expands ? .infinity : nil)
                .frame(minHeight: CoreTap.minimum)
                .padding(.horizontal, 16)
                .background(colors.background, in: shape)
                .overlay(shape.strokeBorder(colors.border, lineWidth: colors.hasBorder ? 1 : 0))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? CoreMotion.pressedScale : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(CoreMotion.press, value: configuration.isPressed)
        }
    }
}

/// The colours of a button by role. A disabled button keeps a readable label on a surface
/// fill, so it reads as off rather than vanishing.
struct CoreButtonColors {
    let role: CoreButton.Role
    let isEnabled: Bool
    let palette: CorePalette

    var foreground: Color {
        if !isEnabled { return palette.textTertiary }
        return switch role {
        case .primary: palette.onAccent
        case .secondary: palette.text
        case .quiet: palette.textSecondary
        case .destructive: palette.dangerInk
        }
    }

    var background: Color {
        if !isEnabled { return role == .quiet ? .clear : palette.surface2 }
        return switch role {
        case .primary: palette.accent
        case .secondary: palette.surface
        case .quiet: .clear
        case .destructive: palette.danger.opacity(0.1)
        }
    }

    var hasBorder: Bool {
        role == .secondary || role == .destructive || (!isEnabled && role == .primary)
    }

    var border: Color {
        switch role {
        case .destructive where isEnabled: palette.danger.opacity(0.35)
        default: palette.border
        }
    }
}

/// An icon-only control with a full 44 pt hit area, however small the glyph draws.
/// It always carries a VoiceOver label.
public struct CoreIconButton: View {
    private let systemImage: String
    private let accessibilityLabel: String
    private let tint: Color?
    private let action: () -> Void
    @Environment(\.corePalette) private var palette

    public init(systemImage: String, accessibilityLabel: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.tint = tint
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .coreIcon(CoreIconSize.inline)
                .foregroundStyle(tint ?? palette.textSecondary)
                .frame(minWidth: CoreTap.minimum, minHeight: CoreTap.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// A small status pill: a dot and a word, so it reads without colour.
public struct CoreBadge: View {
    public enum Tone: Sendable {
        case neutral
        case positive
        case warning
        case danger
        case accent
    }

    private let text: String
    private let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(text: String, tone: Tone = .neutral) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ink)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ink.opacity(0.16), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var ink: Color {
        switch tone {
        case .neutral: palette.textSecondary
        case .positive: palette.positiveInk
        case .warning: palette.warningInk
        case .danger: palette.dangerInk
        case .accent: palette.accentInk
        }
    }
}

/// Adds an accessibility identifier only when one is given.
public struct OptionalIdentifier: ViewModifier {
    private let identifier: String?

    public init(identifier: String?) {
        self.identifier = identifier
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if let identifier, !identifier.isEmpty {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}
