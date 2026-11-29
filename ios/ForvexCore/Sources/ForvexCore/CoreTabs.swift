import SwiftUI

// A flat tab bar for apps that draw their own. Apps on the system `TabView` keep it (and its
// iPad sidebar, `.sidebarAdaptable`); this is for a custom shell such as Train's.

/// One tab: an id, a short title and an SF Symbol.
public struct CoreTabItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String

    public init(id: String, title: String, systemImage: String) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
    }
}

/// Three to five tabs on the surface with a top hairline. The chosen tab turns to body text
/// with a 2 pt accent bar under it, so it reads without colour too. Each tab gets the
/// identifier `tab.<id>` for UI tests. Pass `icon` to draw your own icons (Train's Lucide set).
public struct CoreTabBar<Icon: View>: View {
    private let items: [CoreTabItem]
    @Binding private var selection: String
    private let icon: (CoreTabItem) -> Icon

    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(items: [CoreTabItem], selection: Binding<String>, @ViewBuilder icon: @escaping (CoreTabItem) -> Icon) {
        self.items = items
        self._selection = selection
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let selected = item.id == selection
                Button {
                    selection = item.id
                } label: {
                    VStack(spacing: 4) {
                        icon(item)
                            .accessibilityHidden(true)
                        Text(item.title)
                            .coreFont(13, .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Rectangle()
                            .fill(selected ? palette.accent : Color.clear)
                            .frame(height: 2)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(selected ? palette.text : palette.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: CoreTap.minimum)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab.\(item.id)")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .background(palette.surface.ignoresSafeArea(edges: .bottom))
        .background(palette.canvas.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.border)
                .frame(height: 1)
        }
        .animation(CoreMotion.animation(reduceMotion: reduceMotion), value: selection)
    }
}

extension CoreTabBar where Icon == CoreTabSymbol {
    /// A tab bar with each item's SF Symbol.
    public init(items: [CoreTabItem], selection: Binding<String>) {
        self.init(items: items, selection: selection) { CoreTabSymbol(name: $0.systemImage) }
    }
}

/// The default tab icon: the SF Symbol at the tab size.
public struct CoreTabSymbol: View {
    private let name: String

    public init(name: String) {
        self.name = name
    }

    public var body: some View {
        Image(systemName: name)
            .coreIcon(22, .medium)
            .frame(height: 24)
    }
}
