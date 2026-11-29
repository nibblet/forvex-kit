import SwiftUI

/// The forVEX mark: orange diamonds left and right, slate top and bottom, with gaps.
/// Decorative; the wordmark beside it carries the name.
public struct CoreMark: View {
    private let size: CGFloat
    @Environment(\.corePalette) private var palette

    public init(size: CGFloat = 18) {
        self.size = size
    }

    public var body: some View {
        let side = size * 0.309
        let offset = size * 0.2656
        ZStack {
            diamond(side, CoreColor.markSlate).offset(y: -offset)
            diamond(side, CoreColor.markSlate).offset(y: offset)
            diamond(side, palette.accent).offset(x: -offset)
            diamond(side, palette.accent).offset(x: offset)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func diamond(_ side: CGFloat, _ color: Color) -> some View {
        RoundedRectangle(cornerRadius: side * 0.12, style: .continuous)
            .fill(color)
            .frame(width: side, height: side)
            .rotationEffect(.degrees(45))
    }
}

/// "for" in primary text, "VEX" in the accent, then the app's name. Muted (screen headers)
/// sets the name in secondary text at regular weight; primary (sign-in, splash) sets it bold.
public struct CoreWordmark: View {
    public enum Tone: Sendable {
        case muted
        case primary
    }

    private let app: String?
    private let size: CGFloat
    private let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(app: String?, size: CGFloat = 16, tone: Tone = .muted) {
        self.app = app
        self.size = size
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 0) {
            Text("for").foregroundStyle(palette.text)
            Text("VEX").foregroundStyle(palette.accentInk)
            if let app {
                Text(" \(app)")
                    .fontWeight(tone == .primary ? .bold : .regular)
                    .foregroundStyle(tone == .primary ? palette.text : palette.textSecondary)
            }
        }
        .coreFont(size, .bold)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.map { "forVEX \($0)" } ?? "forVEX")
    }
}

/// The mark and the muted wordmark side by side, as every screen header shows them.
public struct CoreLockup: View {
    private let app: String
    private let size: CGFloat

    public init(app: String, size: CGFloat = 16) {
        self.app = app
        self.size = size
    }

    public var body: some View {
        HStack(spacing: 6) {
            CoreMark(size: size + 2)
            CoreWordmark(app: app, size: size, tone: .muted)
        }
    }
}

/// A tab's header: the lockup over a 22 pt semibold title, with an optional trailing view
/// on the title's baseline.
public struct CoreScreenHeader<Trailing: View>: View {
    private let title: String
    private let app: String?
    private let trailing: Trailing
    @Environment(\.corePalette) private var palette

    /// Pass `app: nil` to show the title alone.
    public init(title: String, app: String?, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.app = app
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let app {
                CoreLockup(app: app)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .coreFont(22, .semibold)
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

extension CoreScreenHeader where Trailing == EmptyView {
    public init(title: String, app: String?) {
        self.init(title: title, app: app) { EmptyView() }
    }
}
