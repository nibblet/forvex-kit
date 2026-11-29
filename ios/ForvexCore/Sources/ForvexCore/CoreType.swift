import SwiftUI

/// Type and motion. Type is SF Pro at the design's point sizes, scaled with Dynamic Type.
public enum CoreType {
    /// Largest text size layouts are built to hold. Apply at each app's root with
    /// `.dynamicTypeSize(...CoreType.maxDynamicType)`.
    public static let maxDynamicType: DynamicTypeSize = .accessibility2

    /// The system text style a design size scales with, by nearest default size.
    public static func textStyle(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<11.5: .caption2     // 11
        case ..<12.5: .caption      // 12
        case ..<14: .footnote       // 13
        case ..<15.5: .subheadline  // 15
        case ..<16.5: .callout      // 16
        case ..<18.5: .body         // 17
        case ..<21: .title3         // 20
        case ..<25: .title2         // 22
        case ..<31: .title          // 28
        default: .largeTitle        // 34
        }
    }
}

extension View {
    /// The design's point size and weight, scaled with Dynamic Type. Use this, or a system
    /// text style, rather than a fixed `.font(.system(size:))`.
    public func coreFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(CoreScaledFont(size: size, weight: weight))
    }

    /// An SF Symbol at a design size and weight, scaled with Dynamic Type like `coreFont`.
    public func coreIcon(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(CoreScaledFont(size: size, weight: weight))
    }

    /// Small all-caps monospaced label for data tags. Not for section headers, which are
    /// sentence case.
    public func coreCaps() -> some View {
        modifier(CoreCaps())
    }
}

private struct CoreScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: CoreType.textStyle(for: size))
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

public struct CoreCaps: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .font(.caption2.weight(.semibold).monospaced())
            .tracking(1.2)
            .textCase(.uppercase)
    }
}

/// One rhythm for every press and state change. Reduce Motion drops the movement.
public enum CoreMotion {
    public static let duration: Double = 0.14
    public static let pressedScale: CGFloat = 0.97

    /// A press: quick, so it feels immediate.
    public static var press: Animation { .easeOut(duration: 0.12) }
    /// A state change (selected, expanded).
    public static var state: Animation { .spring(duration: 0.25, bounce: 0.1) }

    /// The standard change, or none when Reduce Motion is on.
    public static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: duration)
    }
}

/// Press feedback for tappable cards and tiles: a slight sink and dim, no layout change.
/// Reduce Motion keeps the dim and drops the scale.
public struct CorePressableStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Pressed(configuration: configuration)
    }

    private struct Pressed: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? CoreMotion.pressedScale : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(CoreMotion.press, value: configuration.isPressed)
        }
    }
}
