import SwiftUI

// Lists outside a system `List`: rows on their own surface with an optional coloured edge,
// key-value lines, a collapsible section and dividers.

/// One row: an optional leading view, a title, up to two lines of meta, an optional badge and a
/// check for the chosen option. With an action it presses like a card. The left edge carries
/// state (`CoreEdge`), never meaning on its own: say it in the meta or a badge too.
public struct CoreListRow<Leading: View>: View {
    private let title: String
    private let meta: String?
    private let edge: CoreEdge
    private let badge: String?
    private let badgeTone: CoreBadge.Tone
    private let checked: Bool
    private let action: (() -> Void)?
    private let leading: Leading

    @Environment(\.corePalette) private var palette

    public init(
        title: String,
        meta: String? = nil,
        edge: CoreEdge = .neutral,
        badge: String? = nil,
        badgeTone: CoreBadge.Tone = .neutral,
        checked: Bool = false,
        action: (() -> Void)? = nil,
        @ViewBuilder leading: () -> Leading
    ) {
        self.title = title
        self.meta = meta
        self.edge = edge
        self.badge = badge
        self.badgeTone = badgeTone
        self.checked = checked
        self.action = action
        self.leading = leading()
    }

    public var body: some View {
        if let action {
            Button(action: action) { chrome }
                .buttonStyle(CorePressableStyle())
        } else {
            chrome
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CoreRadius.row, style: .continuous)
    }

    private var chrome: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .coreFont(16, .semibold)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let meta, !meta.isEmpty {
                    Text(meta)
                        .coreFont(14)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let badge {
                CoreBadge(text: badge, tone: badgeTone)
            }
            if checked {
                Image(systemName: "checkmark.circle.fill")
                    .coreIcon(20, .semibold)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(minHeight: CoreTap.row)
        .background(palette.surface)
        .overlay(alignment: .leading) {
            edge.color(palette)
                .frame(width: 3)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.border, lineWidth: 1))
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

extension CoreListRow where Leading == EmptyView {
    public init(
        title: String,
        meta: String? = nil,
        edge: CoreEdge = .neutral,
        badge: String? = nil,
        badgeTone: CoreBadge.Tone = .neutral,
        checked: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.init(
            title: title,
            meta: meta,
            edge: edge,
            badge: badge,
            badgeTone: badgeTone,
            checked: checked,
            action: action,
            leading: { EmptyView() }
        )
    }
}

/// A stack of `CoreListRow`s with the standard 8 pt gap.
public struct CoreListGroup<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 8) {
            content
        }
    }
}

/// A caps label on the left and its value on the right, read as one line by VoiceOver.
public struct CoreKeyValue: View {
    private let label: String
    private let value: String
    @Environment(\.corePalette) private var palette

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .coreCaps()
                .foregroundStyle(palette.textTertiary)
            Spacer(minLength: 12)
            Text(value)
                .coreFont(15)
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A titled section that opens and closes, with an optional count. Open by default; pass
/// `isOpen` to own the state.
public struct CoreCollapsibleSection<Content: View>: View {
    private let title: String
    private let count: Int?
    private let isOpen: Binding<Bool>?
    private let content: Content

    @State private var storedOpen = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.corePalette) private var palette

    public init(
        title: String,
        count: Int? = nil,
        isOpen: Binding<Bool>? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.count = count
        self.isOpen = isOpen
        self.content = content()
    }

    private var open: Bool {
        isOpen?.wrappedValue ?? storedOpen
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .coreIcon(13, .semibold)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(palette.textSecondary)
                        .accessibilityHidden(true)
                    Text(title)
                        .coreFont(15, .semibold)
                        .foregroundStyle(palette.text)
                    Spacer(minLength: 8)
                    if let count {
                        Text("\(count)")
                            .coreFont(13, .medium)
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .frame(minHeight: CoreTap.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                content
            }
        }
        .animation(CoreMotion.animation(reduceMotion: reduceMotion), value: open)
    }

    private func toggle() {
        if let isOpen {
            isOpen.wrappedValue.toggle()
        } else {
            storedOpen.toggle()
        }
    }
}

/// A 1 pt hairline: across, down, or across with a caps label in the middle ("or").
public struct CoreDivider: View {
    public enum Kind: Sendable {
        case plain
        case labeled(String)
        case vertical
    }

    private let kind: Kind
    @Environment(\.corePalette) private var palette

    public init(_ kind: Kind = .plain) {
        self.kind = kind
    }

    public var body: some View {
        switch kind {
        case .plain:
            line.frame(height: 1)
        case .labeled(let label):
            HStack(spacing: 12) {
                line.frame(height: 1)
                Text(label)
                    .coreCaps()
                    .foregroundStyle(palette.textTertiary)
                line.frame(height: 1)
            }
        case .vertical:
            line.frame(width: 1)
        }
    }

    private var line: some View {
        Rectangle()
            .fill(palette.border)
            .accessibilityHidden(true)
    }
}
