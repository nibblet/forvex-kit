import SwiftUI

/// An error, warning or confirmation beside the thing it is about. Always an icon and words,
/// never colour alone, and announced to VoiceOver when it appears. Orange is the brand and
/// the call to action, never an error.
public struct CoreInlineMessage: View {
    public enum Kind: Sendable {
        case error
        case warning
        case success
        case info

        var systemImage: String {
            switch self {
            case .error: "exclamationmark.octagon.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .success: "checkmark.circle.fill"
            case .info: "info.circle.fill"
            }
        }
    }

    private let kind: Kind
    private let text: String
    private let isBanner: Bool
    @Environment(\.corePalette) private var palette

    /// `isBanner` draws a filled panel for the top of a screen; plain is a line inside a form.
    public init(_ kind: Kind, _ text: String, isBanner: Bool = false) {
        self.kind = kind
        self.text = text
        self.isBanner = isBanner
    }

    public var body: some View {
        Label {
            Text(text)
                .foregroundStyle(isBanner ? palette.text : ink)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: kind.systemImage)
                .foregroundStyle(color)
        }
        .coreFont(13, .medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(isBanner ? 12 : 0)
        .background {
            if isBanner {
                RoundedRectangle(cornerRadius: CoreRadius.alert, style: .continuous)
                    .fill(color.opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: CoreRadius.alert, style: .continuous)
                            .strokeBorder(color.opacity(0.3), lineWidth: 1)
                    )
            }
        }
        .accessibilityElement(children: .combine)
        .onAppear {
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private var color: Color {
        switch kind {
        case .error: palette.danger
        case .warning: palette.warning
        case .success: palette.positive
        case .info: palette.textSecondary
        }
    }

    private var ink: Color {
        switch kind {
        case .error: palette.dangerInk
        case .warning: palette.warningInk
        case .success: palette.positiveInk
        case .info: palette.textSecondary
        }
    }
}

/// A titled notice card with a coloured left edge, an optional action and an optional close.
public struct CoreAlert: View {
    public enum Tone: Sendable {
        case info
        case positive
        case warning
        case danger
    }

    private let tone: Tone
    private let title: String
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?
    private let onDismiss: (() -> Void)?
    @Environment(\.corePalette) private var palette

    public init(
        tone: Tone,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .coreFont(15, .semibold)
                    .foregroundStyle(palette.text)
                Text(message)
                    .coreFont(14)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .coreFont(14, .semibold)
                        .foregroundStyle(palette.accentInk)
                        .buttonStyle(.plain)
                        .frame(minHeight: CoreTap.minimum, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                // The 44 pt target hangs into the padding so the glyph sits top-right.
                CoreIconButton(systemImage: "xmark", accessibilityLabel: "Close", action: onDismiss)
                    .padding(.top, -12)
                    .padding(.trailing, -10)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: CoreRadius.alert, style: .continuous))
        .overlay {
            HStack {
                edge.frame(width: 3)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: CoreRadius.alert, style: .continuous))
            .allowsHitTesting(false)
        }
        .overlay(
            RoundedRectangle(cornerRadius: CoreRadius.alert, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private var edge: Color {
        switch tone {
        case .info: palette.textSecondary
        case .positive: palette.positive
        case .warning: palette.warning
        case .danger: palette.danger
        }
    }
}

/// What's missing, why, and the action that fills it, the same on every list surface.
public struct CoreEmptyState: View {
    public struct Action {
        public let title: String
        public let systemImage: String
        public let perform: () -> Void

        public init(title: String, systemImage: String, perform: @escaping () -> Void) {
            self.title = title
            self.systemImage = systemImage
            self.perform = perform
        }
    }

    private let systemImage: String
    private let title: String
    private let message: String
    private let action: Action?
    private let bottomInset: CGFloat
    @Environment(\.corePalette) private var palette

    /// `bottomInset` clears a floating tab bar; leave it 0 in sheets.
    public init(systemImage: String, title: String, message: String, action: Action? = nil, bottomInset: CGFloat = 0) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.action = action
        self.bottomInset = bottomInset
    }

    public var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: systemImage)
                .coreIcon(CoreIconSize.hero, .light)
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(title)
                .coreFont(19, .semibold)
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .coreFont(15)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            if let action {
                CoreButton(title: action.title, systemImage: action.systemImage, action: action.perform)
                    .fixedSize()
                    .padding(.top, 8)
            }
            Spacer()
            Spacer().frame(height: bottomInset)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CoreSpace.s6)
    }
}

/// Dims the screen behind a short, blocking job and says what is happening.
public struct CoreWorkingOverlay: View {
    private let message: String
    @Environment(\.corePalette) private var palette

    public init(_ message: String) {
        self.message = message
    }

    public var body: some View {
        ZStack {
            palette.canvas.opacity(0.72).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(palette.accent)
                Text(message)
                    .coreFont(14)
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(24)
            .background {
                // The card surface is see-through; the canvas under it keeps the panel solid.
                let shape = RoundedRectangle(cornerRadius: CoreRadius.card, style: .continuous)
                ZStack {
                    shape.fill(palette.canvas)
                    shape.fill(palette.surface2)
                    shape.strokeBorder(palette.border, lineWidth: 1)
                }
            }
            .corePanelShadow()
            .accessibilityElement(children: .combine)
        }
        .transition(.opacity)
    }
}
