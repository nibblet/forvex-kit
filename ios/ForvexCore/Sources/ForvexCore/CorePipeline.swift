import SwiftUI

// Pipeline colours (0.3.0): one hue per deal stage and one per exit strategy, so every forVEX
// app shows a stage or a strategy in the same colour (Paul, 2026-12-02). They label things;
// they are not chart colours and never carry meaning alone: a stage tag always shows its word,
// and a strategy stripe always sits beside the strategy's name.
//
// Each hue has two steps. `dark` (Tailwind 300 to 400) is for the dark canvas; `light` (700
// to 800) is for light surfaces. Both pass 4.5:1 as text on their own 12 to 16% tint, which is
// how `CoreTag` draws them (tested). Red is kept out: ended stages are grey, since red means an
// error or a destructive action.

/// One pipeline colour, as 24-bit sRGB hex in each scheme.
public struct CoreHue: Equatable, Hashable, Sendable {
    public let dark: UInt32
    public let light: UInt32

    public init(dark: UInt32, light: UInt32) {
        self.dark = dark
        self.light = light
    }

    public static let slate = CoreHue(dark: 0x94A3B8, light: 0x475569)
    public static let sky = CoreHue(dark: 0x7DD3FC, light: 0x0369A1)
    public static let teal = CoreHue(dark: 0x2DD4BF, light: 0x115E59)
    public static let amber = CoreHue(dark: 0xFBBF24, light: 0x92400E)
    public static let cyan = CoreHue(dark: 0x67E8F9, light: 0x155E75)
    public static let indigo = CoreHue(dark: 0xA5B4FC, light: 0x4338CA)
    public static let violet = CoreHue(dark: 0xC4B5FD, light: 0x6D28D9)
    public static let pink = CoreHue(dark: 0xF9A8D4, light: 0xBE185D)
    public static let green = CoreHue(dark: 0x86EFAC, light: 0x166534)
    public static let gray = CoreHue(dark: 0x9CA3AF, light: 0x4B5563)
    public static let blue = CoreHue(dark: 0x60A5FA, light: 0x1D4ED8)
    public static let purple = CoreHue(dark: 0xA78BFA, light: 0x6D28D9)

    public func hex(_ scheme: ColorScheme) -> UInt32 { scheme == .dark ? dark : light }

    /// The tint `CoreTag` fills with: 16% on dark, 12% on light.
    public static func tintOpacity(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.16 : 0.12 }
}

/// Stage colours, keyed by the shared stage keys (Run's, contracts/SHARED_FOUNDATION.md §4).
/// A key nobody knows reads as Lead's slate.
public enum CoreStageHue {
    public static func of(_ stage: String) -> CoreHue {
        switch normal(stage) {
        case "lead": .slate
        case "attempting", "contacted", "appointment", "underwritten": .sky
        case "offer": .teal
        case "contract", "under_contract": .amber
        case "closed", "owned", "inventory": .cyan
        case "rehab": .indigo
        case "listed": .violet
        case "pending": .pink
        case "sold", "assigned", "rented": .green
        case "lost", "dead", "dnc", "do_not_call", "historical", "follow_up": .gray
        default: .slate
        }
    }
}

/// Exit strategy colours. Takes the engine's strategy keys and Run's exit keys alike, so
/// `retail_flip` and `flip` are the same blue. Not picked, or a key nobody knows, is slate.
public enum CoreStrategyHue {
    public static func of(_ strategy: String) -> CoreHue {
        switch normal(strategy) {
        case "retail_flip", "flip", "retail": .blue
        case "assignment", "wholesale": .purple
        case "wholetail": .amber
        case "rental": .teal
        case "brrrr": .green
        case "seller_financing": .pink
        default: .slate
        }
    }
}

private func normal(_ key: String) -> String {
    key.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: "-", with: "_")
        .replacingOccurrences(of: " ", with: "_")
}

extension CorePalette {
    /// A pipeline hue's colour for text and marks in this palette's scheme.
    public func ink(_ hue: CoreHue) -> Color {
        Color(hex: hue.hex(scheme))
    }

    /// The hue's tint, behind a `CoreTag` or a selected chip.
    public func tint(_ hue: CoreHue) -> Color {
        Color(hex: hue.hex(scheme), alpha: CoreHue.tintOpacity(scheme))
    }
}

/// A stage or strategy label: the word in its hue on a tinted capsule. The word carries the
/// meaning; the colour only makes it quicker to find.
public struct CoreTag: View {
    private let text: String
    private let hue: CoreHue
    @Environment(\.corePalette) private var palette

    public init(_ text: String, hue: CoreHue) {
        self.text = text
        self.hue = hue
    }

    public var body: some View {
        Text(text)
            .coreFont(12, .semibold)
            .foregroundStyle(palette.ink(hue))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.tint(hue), in: Capsule())
    }
}

/// A thin vertical bar in a strategy's hue, at a row's leading edge (the earlier underwrite
/// app's exit stripe). Decoration beside a name, so hidden from VoiceOver.
public struct CoreStripe: View {
    private let hue: CoreHue
    @Environment(\.corePalette) private var palette

    public init(_ hue: CoreHue) {
        self.hue = hue
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(palette.ink(hue))
            .frame(width: 4)
            .accessibilityHidden(true)
    }
}

/// WCAG contrast of two 24-bit sRGB colours, and a colour over a background at an opacity.
/// For the tests that hold every hue to 4.5:1.
enum CoreContrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func over(_ color: UInt32, _ background: UInt32, opacity: Double) -> UInt32 {
        var mixed: UInt32 = 0
        for shift: UInt32 in [16, 8, 0] {
            let f = Double((color >> shift) & 0xFF)
            let b = Double((background >> shift) & 0xFF)
            mixed |= UInt32((f * opacity + b * (1 - opacity)).rounded()) << shift
        }
        return mixed
    }

    private static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
