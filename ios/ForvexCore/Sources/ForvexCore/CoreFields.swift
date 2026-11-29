import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Form parts: a text input, a menu select and a segment control. The rules for forms are under
// "Patterns" in docs/DESIGN_SYSTEM.md: the label sits above the field, help sits below it, and
// an error takes the help's place with an icon, so it never relies on colour alone.

/// One option of a select or segment control.
public struct CoreChoice: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    /// The title of the option with `id`, or an empty string when none matches.
    public static func title(of id: String, in options: [CoreChoice]) -> String {
        options.first { $0.id == id }?.title ?? ""
    }
}

/// The small caps label above a field.
struct CoreFieldLabel: View {
    let text: String
    @Environment(\.corePalette) private var palette

    var body: some View {
        Text(text)
            .coreCaps()
            .foregroundStyle(palette.textTertiary)
            .accessibilityHidden(true)
    }
}

/// The line under a field: the error when there is one, otherwise the help.
struct CoreFieldNote: View {
    let error: String?
    let help: String?
    @Environment(\.corePalette) private var palette

    var body: some View {
        if let error, !error.isEmpty {
            Label {
                Text(error)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
            }
            .coreFont(13)
            .foregroundStyle(palette.dangerInk)
            .fixedSize(horizontal: false, vertical: true)
        } else if let help, !help.isEmpty {
            Text(help)
                .coreFont(13)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A labelled text or password field, 44 pt tall, on the ground fill. Focus draws a 3 pt soft
/// accent ring; an error turns the edge danger red and shows under the field with an icon.
public struct CoreInput: View {
    private let label: String
    @Binding private var text: String
    private let placeholder: String
    private let help: String?
    private let error: String?
    private let secure: Bool
    private let disabled: Bool
    private let identifier: String?
    #if canImport(UIKit)
    private let contentType: UITextContentType?
    private let keyboard: UIKeyboardType
    private let capitalization: TextInputAutocapitalization
    #endif
    private let autocorrect: Bool
    private let submit: SubmitLabel
    private let onSubmit: () -> Void
    private var isFocused: FocusState<Bool>.Binding

    @Environment(\.corePalette) private var palette

    #if canImport(UIKit)
    public init(
        label: String,
        text: Binding<String>,
        placeholder: String = "",
        help: String? = nil,
        error: String? = nil,
        secure: Bool = false,
        disabled: Bool = false,
        identifier: String? = nil,
        contentType: UITextContentType? = nil,
        keyboard: UIKeyboardType = .default,
        capitalization: TextInputAutocapitalization = .sentences,
        autocorrect: Bool = true,
        submit: SubmitLabel = .done,
        onSubmit: @escaping () -> Void = {},
        isFocused: FocusState<Bool>.Binding
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.help = help
        self.error = error
        self.secure = secure
        self.disabled = disabled
        self.identifier = identifier
        self.contentType = contentType
        self.keyboard = keyboard
        self.capitalization = capitalization
        self.autocorrect = autocorrect
        self.submit = submit
        self.onSubmit = onSubmit
        self.isFocused = isFocused
    }
    #else
    public init(
        label: String,
        text: Binding<String>,
        placeholder: String = "",
        help: String? = nil,
        error: String? = nil,
        secure: Bool = false,
        disabled: Bool = false,
        identifier: String? = nil,
        autocorrect: Bool = true,
        submit: SubmitLabel = .done,
        onSubmit: @escaping () -> Void = {},
        isFocused: FocusState<Bool>.Binding
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.help = help
        self.error = error
        self.secure = secure
        self.disabled = disabled
        self.identifier = identifier
        self.autocorrect = autocorrect
        self.submit = submit
        self.onSubmit = onSubmit
        self.isFocused = isFocused
    }
    #endif

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoreFieldLabel(text: label)
            field
                .coreFont(15)
                .foregroundStyle(palette.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(minHeight: CoreTap.minimum)
                .background(palette.ground, in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: isFocused.wrappedValue ? 3 : 1))
                .accessibilityLabel(label)
                .accessibilityHint(error ?? help ?? "")
            CoreFieldNote(error: error, help: help)
        }
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CoreRadius.field, style: .continuous)
    }

    private var borderColor: Color {
        if let error, !error.isEmpty { return palette.danger }
        if isFocused.wrappedValue { return palette.accentSoft }
        return palette.borderStrong
    }

    private var prompt: Text {
        Text(placeholder).foregroundStyle(palette.textTertiary)
    }

    @ViewBuilder
    private var field: some View {
        if secure {
            SecureField("", text: $text, prompt: prompt)
                .focused(isFocused)
                .textFieldStyle(.plain)
                #if canImport(UIKit)
                .textContentType(contentType)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled(true)
                .submitLabel(submit)
                .onSubmit(onSubmit)
                .modifier(OptionalIdentifier(identifier: identifier))
        } else {
            TextField("", text: $text, prompt: prompt)
                .focused(isFocused)
                .textFieldStyle(.plain)
                #if canImport(UIKit)
                .keyboardType(keyboard)
                .textContentType(contentType)
                .textInputAutocapitalization(capitalization)
                #endif
                .autocorrectionDisabled(!autocorrect)
                .submitLabel(submit)
                .onSubmit(onSubmit)
                .modifier(OptionalIdentifier(identifier: identifier))
        }
    }
}

/// A labelled menu of a few options, drawn like a field. More than about seven options, or any
/// that need searching, belong on a pushed list screen instead.
public struct CoreSelect: View {
    private let label: String
    private let options: [CoreChoice]
    @Binding private var selection: String
    private let help: String?
    private let error: String?
    @Environment(\.corePalette) private var palette

    public init(label: String, options: [CoreChoice], selection: Binding<String>, help: String? = nil, error: String? = nil) {
        self.label = label
        self.options = options
        self._selection = selection
        self.help = help
        self.error = error
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoreFieldLabel(text: label)
            Menu {
                ForEach(options) { option in
                    Button(option.title) { selection = option.id }
                }
            } label: {
                HStack {
                    Text(selectedTitle)
                        .coreFont(15)
                        .foregroundStyle(palette.text)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .coreIcon(13, .semibold)
                        .foregroundStyle(palette.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: CoreTap.minimum)
                .background(palette.ground, in: shape)
                .overlay(shape.strokeBorder(hasError ? palette.danger : palette.borderStrong, lineWidth: 1))
                .contentShape(shape)
            }
            .accessibilityLabel(label)
            .accessibilityValue(selectedTitle)
            CoreFieldNote(error: error, help: help)
        }
    }

    private var hasError: Bool { !(error ?? "").isEmpty }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CoreRadius.field, style: .continuous)
    }

    private var selectedTitle: String {
        CoreChoice.title(of: selection, in: options)
    }
}

/// Two to four short, equal choices in a capsule track. The chosen one fills with the accent.
public struct CoreSegmentControl: View {
    private let options: [CoreChoice]
    @Binding private var selection: String
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(options: [CoreChoice], selection: Binding<String>) {
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let selected = option.id == selection
                Button {
                    selection = option.id
                } label: {
                    Text(option.title)
                        .coreFont(14, .semibold)
                        .foregroundStyle(selected ? palette.onAccent : palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 36)
                        .background(selected ? palette.accent : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .frame(minHeight: CoreTap.minimum)
        .background(palette.ground, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
        .animation(CoreMotion.animation(reduceMotion: reduceMotion), value: selection)
    }
}
