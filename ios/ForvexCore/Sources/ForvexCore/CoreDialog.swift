import SwiftUI

// A centred dialog and the confirmation pattern built on it. For a choice among actions on an
// item, use the system `.confirmationDialog`; use these when the owner must read a sentence
// before agreeing, above all before something is deleted.

/// A modal card over a dimmed screen: title, message, a secondary and a primary button, and a
/// close button. Tapping outside or pressing Escape closes it.
public struct CoreDialog: View {
    private let title: String
    private let message: String
    private let secondaryTitle: String
    private let primaryTitle: String
    private let primaryRole: CoreButton.Role
    private let onSecondary: () -> Void
    private let onPrimary: () -> Void
    private let onClose: () -> Void

    @Environment(\.corePalette) private var palette

    public init(
        title: String,
        message: String,
        secondaryTitle: String,
        primaryTitle: String,
        primaryRole: CoreButton.Role = .primary,
        onSecondary: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.secondaryTitle = secondaryTitle
        self.primaryTitle = primaryTitle
        self.primaryRole = primaryRole
        self.onSecondary = onSecondary
        self.onPrimary = onPrimary
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Text(title)
                        .coreFont(18, .semibold)
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    CoreIconButton(systemImage: "xmark", accessibilityLabel: "Close", tint: palette.textSecondary, action: onClose)
                }
                Text(message)
                    .coreFont(14)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        CoreButton(title: secondaryTitle, role: .secondary, action: onSecondary)
                        CoreButton(title: primaryTitle, role: primaryRole, action: onPrimary)
                    }
                    // Large text: stack the buttons, the primary on top.
                    VStack(spacing: 8) {
                        CoreButton(title: primaryTitle, role: primaryRole, expands: true, action: onPrimary)
                        CoreButton(title: secondaryTitle, role: .secondary, expands: true, action: onSecondary)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 460)
            .background {
                // The surface is see-through; the canvas underneath keeps the card solid.
                let card = RoundedRectangle(cornerRadius: CoreRadius.large, style: .continuous)
                ZStack {
                    card.fill(palette.canvas)
                    card.fill(palette.surface2)
                    card.strokeBorder(palette.border, lineWidth: 1)
                }
            }
            .corePanelShadow()
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, onClose)
        }
        .background {
            Button("", action: onClose)
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// What a confirmation says. Destructive copy names what goes, what stays, and that it can't
/// be undone; the confirm button repeats the verb ("Delete scan"), never "OK" or "Yes".
public struct CoreConfirmation: Sendable {
    public let title: String
    public let message: String
    public let confirmTitle: String
    public let cancelTitle: String
    public let isDestructive: Bool

    public init(title: String, message: String, confirmTitle: String, cancelTitle: String = "Cancel", isDestructive: Bool = true) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.isDestructive = isDestructive
    }
}

extension View {
    /// Asks before an action with a `CoreDialog`. Cancel, the close button, tapping outside and
    /// Escape all dismiss without acting; only the confirm button runs `action`, after the
    /// dialog has closed. On iOS the dialog is presented over the whole window (tab bar and
    /// navigation bar included), so this can be attached anywhere, even to a `List` section.
    public func coreConfirm(
        isPresented: Binding<Bool>,
        _ confirmation: CoreConfirmation,
        action: @escaping () -> Void
    ) -> some View {
        modifier(CoreConfirmModifier(isPresented: isPresented, confirmation: confirmation, action: action))
    }
}

private struct CoreConfirmModifier: ViewModifier {
    @Binding var isPresented: Bool
    let confirmation: CoreConfirmation
    let action: () -> Void

    @State private var showsCover = false
    @State private var confirmed = false
    @Environment(\.corePalette) private var palette

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onChange(of: isPresented, initial: true) { _, presented in
                // No slide: the dialog fades in on its own over a clear cover.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showsCover = presented }
            }
            .fullScreenCover(isPresented: $showsCover, onDismiss: finish) {
                CoreConfirmCover(confirmation: confirmation, onCancel: cancel, onConfirm: confirm)
                    .environment(\.corePalette, palette)
                    .presentationBackground(.clear)
            }
        #else
        content
            .overlay {
                if isPresented {
                    CoreConfirmCover(confirmation: confirmation, onCancel: cancel, onConfirm: confirm)
                }
            }
            .onChange(of: isPresented) { _, presented in
                if !presented { finish() }
            }
        #endif
    }

    private func cancel() {
        confirmed = false
        isPresented = false
    }

    private func confirm() {
        confirmed = true
        isPresented = false
    }

    /// Runs once the dialog is gone, so an action that dismisses or presents a screen doesn't
    /// collide with the dialog closing.
    private func finish() {
        // A swipe or the system closing the cover counts as cancel.
        if isPresented { isPresented = false }
        guard confirmed else { return }
        confirmed = false
        action()
    }
}

/// The dialog for `coreConfirm`, fading in over whatever presents it.
private struct CoreConfirmCover: View {
    let confirmation: CoreConfirmation
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CoreDialog(
            title: confirmation.title,
            message: confirmation.message,
            secondaryTitle: confirmation.cancelTitle,
            primaryTitle: confirmation.confirmTitle,
            primaryRole: confirmation.isDestructive ? .destructive : .primary,
            onSecondary: onCancel,
            onPrimary: onConfirm,
            onClose: onCancel
        )
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { appeared = true }
        }
    }
}
