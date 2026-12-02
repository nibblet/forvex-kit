import SwiftUI

// forVEX Core tokens. One set for every forVEX iPhone and iPad app; change a value here,
// never in an app. See docs/DESIGN_SYSTEM.md.
//
// 0.1.0 (Paul, 2026-11-29): the dark palette is Train's look, the darker canvas with
// see-through cards, so Build and Scan match Train rather than the other way round.

extension Color {
    /// A colour from a 24-bit hex value such as `0xF97316`, in sRGB.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// Every value, named once. Apps read colours through `CorePalette` (the environment's
/// `corePalette`) so light and dark resolve in one place; use `CoreColor` directly only for
/// a value that never changes with the scheme.
public enum CoreColor {
    // Brand and status, the same in both schemes.
    public static let canvas = Color(hex: 0x080A0C)
    public static let accent = Color(hex: 0xF97316)
    public static let positive = Color(hex: 0x2DD4BF)
    public static let warning = Color(hex: 0xF59E0B)
    /// Danger on dark surfaces. `#F87171` reads at 7.2:1 on the canvas, where `#EF4444`
    /// managed 5.3:1.
    public static let danger = Color(hex: 0xF87171)
    public static let onAccent = Color(hex: 0x080A0C)

    /// The slate diamonds of the forVEX mark.
    public static let markSlate = Color(hex: 0x3A3D48)
    /// The warm white of the blueprint grid.
    public static let blueprint = Color(hex: 0xFFF8F0)

    // Inks for text on light surfaces, where the brand colours are too pale to read.
    public static let accentInkLight = Color(hex: 0xA94E0F)
    public static let positiveInkLight = Color(hex: 0x1F9082)
    public static let warningInkLight = Color(hex: 0xA76B07)
    public static let dangerInkLight = Color(hex: 0xA32E2E)
    public static let dangerLight = Color(hex: 0xEF4444)

    // Dark: see-through white over the canvas, so the blueprint shows faintly through a card.
    // Over the bare canvas a card reads about #131517 and surface2 about #1C1E1F.
    public static let darkSurface = Color.white.opacity(0.045)
    public static let darkSurface2 = Color.white.opacity(0.08)
    public static let darkBorder = Color.white.opacity(0.09)
    public static let darkBorderStrong = Color.white.opacity(0.12)
    public static let darkGround = Color.white.opacity(0.06)
    public static let darkText = Color(hex: 0xF1F5F9)
    /// 7.7:1 on the canvas. Anything the owner needs to read.
    public static let darkTextSecondary = Color(hex: 0x94A3B8)
    /// 4.2:1 on the canvas, 3.5:1 on surface2: placeholders, decoration and disabled labels only.
    public static let darkTextTertiary = Color(hex: 0x64748B)

    // Light: solid surfaces. Only apps that support light mode use these (Build today).
    public static let lightCanvas = Color(hex: 0xF6F7F7)
    public static let lightSurface = Color(hex: 0xFFFFFF)
    public static let lightSurface2 = Color(hex: 0xF9F9F9)
    public static let lightBorder = Color(hex: 0xE2E2E2)
    public static let lightBorderStrong = Color(hex: 0xC9CACA)
    public static let lightText = Color(hex: 0x080A0C)
    public static let lightTextSecondary = Color(hex: 0x606263)
    public static let lightTextTertiary = Color(hex: 0x8A8B8C)
    public static let lightGround = Color(hex: 0xF5F5F5)
}

/// The colours a view draws with, by role. Read it from the environment:
/// `@Environment(\.corePalette) private var palette`.
public struct CorePalette: Sendable {
    public let canvas: Color
    public let surface: Color
    public let surface2: Color
    public let border: Color
    public let borderStrong: Color
    public let text: Color
    public let textSecondary: Color
    public let textTertiary: Color
    public let ground: Color
    public let accent: Color
    public let accentInk: Color
    public let accentSoft: Color
    public let onAccent: Color
    public let positive: Color
    public let positiveInk: Color
    public let warning: Color
    public let warningInk: Color
    public let danger: Color
    public let dangerInk: Color
    /// Which scheme this palette is for, so a pipeline hue (`CoreHue`) picks its step.
    public let scheme: ColorScheme

    public init(
        canvas: Color, surface: Color, surface2: Color, border: Color, borderStrong: Color,
        text: Color, textSecondary: Color, textTertiary: Color, ground: Color,
        accent: Color, accentInk: Color, accentSoft: Color, onAccent: Color,
        positive: Color, positiveInk: Color, warning: Color, warningInk: Color,
        danger: Color, dangerInk: Color, scheme: ColorScheme = .dark
    ) {
        self.canvas = canvas
        self.surface = surface
        self.surface2 = surface2
        self.border = border
        self.borderStrong = borderStrong
        self.text = text
        self.textSecondary = textSecondary
        self.textTertiary = textTertiary
        self.ground = ground
        self.accent = accent
        self.accentInk = accentInk
        self.accentSoft = accentSoft
        self.onAccent = onAccent
        self.positive = positive
        self.positiveInk = positiveInk
        self.warning = warning
        self.warningInk = warningInk
        self.danger = danger
        self.dangerInk = dangerInk
        self.scheme = scheme
    }

    public static let dark = CorePalette(
        canvas: CoreColor.canvas,
        surface: CoreColor.darkSurface,
        surface2: CoreColor.darkSurface2,
        border: CoreColor.darkBorder,
        borderStrong: CoreColor.darkBorderStrong,
        text: CoreColor.darkText,
        textSecondary: CoreColor.darkTextSecondary,
        textTertiary: CoreColor.darkTextTertiary,
        ground: CoreColor.darkGround,
        accent: CoreColor.accent,
        accentInk: CoreColor.accent,
        accentSoft: CoreColor.accent.opacity(0.4),
        onAccent: CoreColor.onAccent,
        positive: CoreColor.positive,
        positiveInk: CoreColor.positive,
        warning: CoreColor.warning,
        warningInk: CoreColor.warning,
        danger: CoreColor.danger,
        dangerInk: CoreColor.danger
    )

    public static let light = CorePalette(
        canvas: CoreColor.lightCanvas,
        surface: CoreColor.lightSurface,
        surface2: CoreColor.lightSurface2,
        border: CoreColor.lightBorder,
        borderStrong: CoreColor.lightBorderStrong,
        text: CoreColor.lightText,
        textSecondary: CoreColor.lightTextSecondary,
        textTertiary: CoreColor.lightTextTertiary,
        ground: CoreColor.lightGround,
        accent: CoreColor.accent,
        accentInk: CoreColor.accentInkLight,
        accentSoft: CoreColor.accent.opacity(0.4),
        onAccent: CoreColor.onAccent,
        positive: CoreColor.positive,
        positiveInk: CoreColor.positiveInkLight,
        warning: CoreColor.warning,
        warningInk: CoreColor.warningInkLight,
        danger: CoreColor.dangerLight,
        dangerInk: CoreColor.dangerInkLight,
        scheme: .light
    )

    public static func resolve(_ scheme: ColorScheme) -> CorePalette {
        scheme == .dark ? .dark : .light
    }
}

private struct CorePaletteKey: EnvironmentKey {
    static let defaultValue = CorePalette.dark
}

extension EnvironmentValues {
    /// The palette for this part of the screen. Dark unless an app sets it (`.coreThemed()`
    /// follows the colour scheme).
    public var corePalette: CorePalette {
        get { self[CorePaletteKey.self] }
        set { self[CorePaletteKey.self] = newValue }
    }
}

/// The 4 pt spacing scale.
public enum CoreSpace {
    public static let s1: CGFloat = 4
    public static let s2: CGFloat = 8
    public static let s3: CGFloat = 12
    public static let s4: CGFloat = 16
    public static let s5: CGFloat = 20
    public static let s6: CGFloat = 24
    public static let s8: CGFloat = 32
    public static let s10: CGFloat = 40
    public static let s12: CGFloat = 48
}

/// Corner radii. Always drawn with `.continuous` corners.
public enum CoreRadius {
    public static let field: CGFloat = 8
    public static let button: CGFloat = 12
    public static let row: CGFloat = 12
    public static let nested: CGFloat = 12
    public static let alert: CGFloat = 12
    public static let card: CGFloat = 16
    public static let large: CGFloat = 20
}

/// Touch targets.
public enum CoreTap {
    /// Smallest tap area, per Apple's guidance. A control can draw smaller; its hit area can't.
    public static let minimum: CGFloat = 44
    /// A settings row reads better at 50 pt.
    public static let row: CGFloat = 50
}

/// Symbol sizes by role. Use with `.coreIcon(_:_:)` so they scale with the text size.
public enum CoreIconSize {
    public static let badge: CGFloat = 11
    public static let inline: CGFloat = 17
    public static let tab: CGFloat = 25
    public static let hero: CGFloat = 44
}

/// Shadows, for floating panels only (dialogs, sheets drawn by hand, popovers). Cards and
/// rows are flat with a hairline edge.
public enum CoreShadow {
    public static let panelOpacity = 0.18
    public static let panelRadius: CGFloat = 16
    public static let panelY: CGFloat = 8
    public static let nestedOpacity = 0.08
    public static let nestedRadius: CGFloat = 6
    public static let nestedY: CGFloat = 2
}

extension View {
    /// The shadow under a floating panel. Not for cards.
    public func corePanelShadow() -> some View {
        shadow(color: .black.opacity(CoreShadow.panelOpacity), radius: CoreShadow.panelRadius, x: 0, y: CoreShadow.panelY)
    }

    public func coreNestedShadow() -> some View {
        shadow(color: .black.opacity(CoreShadow.nestedOpacity), radius: CoreShadow.nestedRadius, x: 0, y: CoreShadow.nestedY)
    }
}

/// A status edge or dot colour by meaning.
public enum CoreEdge: Equatable, Sendable {
    case neutral
    case positive
    case warning
    case danger
    case accent

    public func color(_ palette: CorePalette) -> Color {
        switch self {
        case .neutral: palette.textTertiary
        case .positive: palette.positive
        case .warning: palette.warning
        case .danger: palette.danger
        case .accent: palette.accent
        }
    }
}
