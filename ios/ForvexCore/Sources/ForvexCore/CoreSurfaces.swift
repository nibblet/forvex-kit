import SwiftUI

/// A card: Core surface, card radius with continuous corners, a hairline edge, no shadow.
public struct CoreCard<Content: View>: View {
    public enum Padding: Sendable {
        case none
        case sm
        case md
        case lg

        var value: CGFloat {
            switch self {
            case .none: 0
            case .sm: 12
            case .md: 20
            case .lg: 32
            }
        }
    }

    private let padding: Padding
    private let content: Content

    public init(padding: Padding = .md, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding.value)
            .frame(maxWidth: .infinity, alignment: .leading)
            .coreSurface(radius: CoreRadius.card)
    }
}

/// A surface inside a card (a quote, a sub-panel): surface2 at the nested radius.
public struct CoreNestedSurface<Content: View>: View {
    private let content: Content
    @Environment(\.corePalette) private var palette

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface2, in: RoundedRectangle(cornerRadius: CoreRadius.nested, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CoreRadius.nested, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
    }
}

private struct CoreSurfaceModifier: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat
    @Environment(\.corePalette) private var palette

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
    }
}

extension View {
    /// The card surface on any view, for call sites that can't wrap in `CoreCard`.
    public func coreSurface(radius: CGFloat = CoreRadius.card, padding: CGFloat = 0) -> some View {
        modifier(CoreSurfaceModifier(radius: radius, padding: padding))
    }
}

/// The blueprint grid behind a screen: a 32 pt minor grid over a 160 pt major grid.
/// Neutral for browsing, active (orange) for capture and live work, review for wide reading.
public struct CoreBlueprint: View {
    public enum Variant: Sendable {
        case neutral
        case active
        case review
    }

    private let variant: Variant

    public init(_ variant: Variant = .neutral) {
        self.variant = variant
    }

    public var body: some View {
        let spec = spec
        let minor = spec.color.opacity(spec.minorOpacity)
        let major = spec.color.opacity(spec.majorOpacity)
        return Canvas { context, size in
            Self.stroke(context, size, step: spec.minor, color: minor)
            Self.stroke(context, size, step: spec.major, color: major)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var spec: (major: CGFloat, minor: CGFloat, color: Color, majorOpacity: Double, minorOpacity: Double) {
        switch variant {
        case .neutral: (160, 32, CoreColor.blueprint, 0.03, 0.015)
        case .active: (160, 32, CoreColor.accent, 0.04, 0.02)
        case .review: (240, 48, CoreColor.blueprint, 0.03, 0.015)
        }
    }

    private static func stroke(_ context: GraphicsContext, _ size: CGSize, step: CGFloat, color: Color) {
        var path = Path()
        var x: CGFloat = 0
        while x <= size.width {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            x += step
        }
        var y: CGFloat = 0
        while y <= size.height {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            y += step
        }
        context.stroke(path, with: .color(color), lineWidth: 1)
    }
}

private struct CoreScreenBackground: ViewModifier {
    let blueprint: CoreBlueprint.Variant?
    @Environment(\.corePalette) private var palette
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    palette.canvas
                    // The grid is drawn for dark only; on the light canvas it reads as dirt.
                    if let blueprint, scheme == .dark {
                        CoreBlueprint(blueprint)
                    }
                }
                .ignoresSafeArea()
            }
    }
}

extension View {
    /// The Core canvas behind a whole screen, with the blueprint grid unless `nil`.
    public func coreScreen(_ blueprint: CoreBlueprint.Variant? = .neutral) -> some View {
        modifier(CoreScreenBackground(blueprint: blueprint))
    }

    /// A `List` or `Form` on the Core canvas: hides the system background so the canvas and
    /// grid show, and draws rows on the card surface.
    public func coreListCanvas(_ blueprint: CoreBlueprint.Variant? = .neutral) -> some View {
        modifier(CoreListCanvas(blueprint: blueprint))
    }

    /// Sets `corePalette` from the colour scheme. Apply once at the app's root.
    public func coreThemed() -> some View {
        modifier(CoreThemed())
    }
}

private struct CoreListCanvas: ViewModifier {
    let blueprint: CoreBlueprint.Variant?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .coreScreen(blueprint)
    }
}

private struct CoreThemed: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .environment(\.corePalette, CorePalette.resolve(scheme))
            .tint(CoreColor.accent)
    }
}
