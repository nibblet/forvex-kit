import SwiftUI

// Building blocks for Settings and other grouped screens. The layout (which groups, in which
// order) is in docs/SETTINGS_STANDARD.md; these are only the parts.

/// The initials in the account badge, the same rule in every forVEX app: the first letters
/// of the name's first two words, one letter for a one-word name; with no name, the email's
/// local part split on `. _ - +` the same way ("paul.cobb@" gives PC, "paul@" gives P).
public enum AccountInitials {
    public static func of(name: String?, email: String?) -> String {
        let fromName = initials(of: (name ?? "").split(whereSeparator: { $0.isWhitespace }))
        if !fromName.isEmpty { return fromName }
        // Keep an empty local part ("@example.com") so the domain is never read as a name.
        let local = (email ?? "").trimmingCharacters(in: .whitespaces)
            .split(separator: "@", omittingEmptySubsequences: false).first ?? ""
        let fromEmail = initials(of: local.split(whereSeparator: { ".-_+".contains($0) }))
        return fromEmail.isEmpty ? "?" : fromEmail
    }

    private static func initials(of words: [Substring]) -> String {
        words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }
}

/// The signed-in account card: a 52 pt initials badge, "Signed in to forVEX <App>", the name
/// when known, and the email on one line cut in the middle. Nothing to tap.
public struct CoreAccountHero: View {
    private let app: String
    private let name: String?
    private let email: String?
    @Environment(\.corePalette) private var palette

    public init(app: String, name: String?, email: String?) {
        self.app = app
        self.name = name
        self.email = email
    }

    public var body: some View {
        HStack(spacing: 14) {
            Text(AccountInitials.of(name: name, email: email))
                .coreFont(20, .semibold)
                .foregroundStyle(palette.accentInk)
                .frame(width: 52, height: 52)
                .background(Circle().fill(palette.accent.opacity(0.15)))
                .overlay(Circle().strokeBorder(palette.accent.opacity(0.35), lineWidth: 1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Signed in to forVEX \(app)")
                    .coreFont(13)
                    .foregroundStyle(palette.textSecondary)
                if let name, !name.isEmpty {
                    Text(name)
                        .coreFont(17, .semibold)
                        .foregroundStyle(palette.text)
                }
                if let email, !email.isEmpty {
                    Text(email)
                        .coreFont(14)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A section header outside its card: 13 pt semibold, secondary, sentence case. Named for
/// the job, never the same words as the only row under it.
public struct CoreSectionHeader: View {
    private let text: String
    @Environment(\.corePalette) private var palette

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .coreFont(13, .semibold)
            .foregroundStyle(palette.textSecondary)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section footer outside its card: what the setting does, what leaves the device and to
/// whom, ending with who it applies to. Three lines at most.
public struct CoreSectionFooter: View {
    private let text: String
    @Environment(\.corePalette) private var palette

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .coreFont(13)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Who a setting applies to, for the end of a footer.
public enum CoreAppliesTo {
    public static func device(_ device: String) -> String { "Applies to this \(device)." }
    public static let account = "Applies to your account on every device."
    public static let workspace = "Applies to everyone in this workspace."
}

/// One row of a settings card. At least 50 pt tall with 16 pt side padding.
public struct CoreSettingsRow: View {
    public enum Kind: Sendable {
        /// Opens a screen: title, optional subtitle, chevron.
        case navigation
        /// Shows a value: title and a trailing secondary value.
        case value(String)
        /// Runs something: accent text.
        case action
        /// Leaves the app: title and the outward arrow.
        case link
        /// Deletes or erases: danger red, used for nothing else.
        case destructive
        /// Signs out and similar: primary text, not red.
        case plain
    }

    private let title: String
    private let subtitle: String?
    private let systemImage: String?
    private let kind: Kind
    @Environment(\.corePalette) private var palette

    /// In one card, give every row an icon or none.
    public init(_ title: String, subtitle: String? = nil, systemImage: String? = nil, kind: Kind = .navigation) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.kind = kind
    }

    public var body: some View {
        HStack(spacing: 12) {
            if let systemImage {
                Image(systemName: systemImage)
                    .coreIcon(CoreIconSize.inline, .medium)
                    .foregroundStyle(iconColor)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .coreFont(16, kind.isAction ? .semibold : .regular)
                    .foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .coreFont(13)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16)
        .frame(minHeight: CoreTap.row)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailing: some View {
        switch kind {
        case .navigation:
            Image(systemName: "chevron.right")
                .coreIcon(13, .semibold)
                .foregroundStyle(palette.textTertiary)
                .accessibilityHidden(true)
        case .value(let value):
            Text(value)
                .coreFont(15)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
        case .link:
            Image(systemName: "arrow.up.right")
                .coreIcon(13, .semibold)
                .foregroundStyle(palette.textTertiary)
                .accessibilityHidden(true)
        case .action, .destructive, .plain:
            EmptyView()
        }
    }

    private var titleColor: Color {
        switch kind {
        case .action: palette.accentInk
        case .destructive: palette.dangerInk
        default: palette.text
        }
    }

    private var iconColor: Color {
        switch kind {
        case .destructive: palette.dangerInk
        case .action: palette.accentInk
        default: palette.textSecondary
        }
    }
}

private extension CoreSettingsRow.Kind {
    var isAction: Bool {
        switch self {
        case .action, .destructive: true
        default: false
        }
    }
}

/// A switch row: title, a one-line subtitle on what it powers, the switch in the accent.
public struct CoreToggleRow: View {
    private let title: String
    private let subtitle: String?
    private let systemImage: String?
    @Binding private var isOn: Bool
    @Environment(\.corePalette) private var palette

    public init(_ title: String, subtitle: String? = nil, systemImage: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self._isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .coreIcon(CoreIconSize.inline, .medium)
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .coreFont(16)
                        .foregroundStyle(palette.text)
                    if let subtitle {
                        Text(subtitle)
                            .coreFont(13)
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .tint(palette.accent)
        .padding(.horizontal, 16)
        .frame(minHeight: CoreTap.row)
    }
}

/// The divider between rows in a settings card, inset to the text.
public struct CoreRowDivider: View {
    private let hasIcon: Bool
    @Environment(\.corePalette) private var palette

    /// `hasIcon` insets past the 24 pt icon column so the line starts under the text.
    public init(hasIcon: Bool = false) {
        self.hasIcon = hasIcon
    }

    public var body: some View {
        Rectangle()
            .fill(palette.border)
            .frame(height: 1)
            .padding(.leading, hasIcon ? 16 + 24 + 12 : 16)
    }
}

/// One option of a choice that changes how the app behaves: an icon tile, a title and one
/// line on what picking it does. Selected: accent edge, light accent wash, filled check.
/// Not selected: an empty ring, so the choice reads without colour. Stack them with an 8 to
/// 10 pt gap and no container; two or three across on iPad.
public struct CoreChoiceCard: View {
    private let title: String
    private let detail: String
    private let systemImage: String
    private let isSelected: Bool
    private let action: () -> Void
    @Environment(\.corePalette) private var palette

    public init(title: String, detail: String, systemImage: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: systemImage)
                    .coreIcon(18, .medium)
                    .foregroundStyle(isSelected ? palette.accentInk : palette.textSecondary)
                    .frame(width: 40, height: 40)
                    .background(
                        (isSelected ? palette.accent.opacity(0.15) : palette.surface2),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .coreFont(15, .semibold)
                        .foregroundStyle(palette.text)
                    Text(detail)
                        .coreFont(13)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .coreIcon(CoreIconSize.inline + 3, .medium)
                    .foregroundStyle(isSelected ? palette.accent : palette.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: CoreTap.minimum, alignment: .leading)
            .background(isSelected ? palette.accent.opacity(0.08) : palette.surface, in: shape)
            .overlay(shape.strokeBorder(isSelected ? palette.accent.opacity(0.6) : palette.border, lineWidth: 1))
            .contentShape(shape)
            .animation(CoreMotion.state, value: isSelected)
        }
        .buttonStyle(CorePressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CoreRadius.row, style: .continuous)
    }
}
