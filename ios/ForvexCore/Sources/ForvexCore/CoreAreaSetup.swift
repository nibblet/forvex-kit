#if os(iOS)
import SwiftUI
@preconcurrency import MapKit

// The shared "Where do you work?" step. Every forVEX app shows it once per workspace during
// first-run setup (and from Settings › Home market), so the person is asked one time, not once
// per app. Search is Apple's (MapKit address completion on the phone); nothing leaves the phone
// until the app saves the pick through forvex-apps-api. See docs/LOCATION.md.

/// Apple's address completion, narrowed to addresses, cities and ZIPs.
@MainActor
final class CoreAreaSearch: ObservableObject {
    struct Suggestion: Identifiable, Equatable {
        let id: Int
        let title: String
        let subtitle: String
    }

    @Published private(set) var suggestions: [Suggestion] = []
    @Published private(set) var failed = false

    private let completer = MKLocalSearchCompleter()
    private let relay = CompleterRelay()
    private var completions: [MKLocalSearchCompletion] = []

    init() {
        relay.owner = self
        completer.delegate = relay
        completer.resultTypes = .address
        // The lower 48 states, so a bare city name finds the US one first.
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 39.5, longitude: -98.35),
            span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 60)
        )
    }

    func update(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            completer.cancel()
            completions = []
            suggestions = []
            failed = false
            return
        }
        completer.queryFragment = trimmed
    }

    func clear() {
        completer.cancel()
        completions = []
        suggestions = []
    }

    /// The picked suggestion as a place. Nil when Apple has nothing for it.
    func resolve(_ suggestion: Suggestion) async throws -> CoreArea? {
        guard completions.indices.contains(suggestion.id) else { return nil }
        let request = MKLocalSearch.Request(completion: completions[suggestion.id])
        request.resultTypes = .address
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { return nil }
        let mark = item.placemark
        return CoreArea(
            zip: CoreArea.normalizedZip(mark.postalCode) ?? "",
            city: mark.locality,
            state: CoreArea.stateCode(mark.administrativeArea),
            timeZone: item.timeZone?.identifier,
            latitude: mark.coordinate.latitude,
            longitude: mark.coordinate.longitude
        )
    }
}

extension CoreAreaSearch {
    fileprivate func received(_ results: [MKLocalSearchCompletion]) {
        completions = Array(results.prefix(6))
        suggestions = completions.enumerated().map { index, item in
            Suggestion(id: index, title: item.title, subtitle: item.subtitle)
        }
        failed = false
    }

    fileprivate func searchFailed() {
        completions = []
        suggestions = []
        failed = true
    }
}

/// The completer's delegate. MapKit calls it on the main thread, where the completer was made.
private final class CompleterRelay: NSObject, MKLocalSearchCompleterDelegate {
    weak var owner: CoreAreaSearch?

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        MainActor.assumeIsolated { owner?.received(results) }
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { owner?.searchFailed() }
    }
}

/// "Where do you work?": a search field with Apple's suggestions, the picked place, a ZIP field
/// when the place has more than one, and Save. A typed five-digit ZIP saves on its own.
///
/// The app saves the pick in `onSave` (usually `CoreHomeMarketClient.set`); a thrown error shows
/// under the button and nothing typed is lost. `onSkip` adds "Not now".
public struct CoreAreaSetupView: View {
    public static let defaultMessage =
        "Your ZIP sets local prices, comps and defaults in every forVEX app. You only set it once."
    public static let footer =
        "Saved to your workspace, so Build, Deal, Train and Scan all use it. Change it in Settings. Applies to everyone in the workspace."

    private let title: String
    private let message: String
    private let saveTitle: String
    private let onSave: @MainActor (CoreArea) async throws -> Void
    private let onSkip: (() -> Void)?

    @StateObject private var search = CoreAreaSearch()
    @State private var query: String
    @State private var picked: CoreArea?
    @State private var zipText: String
    @State private var errorText: String?
    @State private var resolving = false
    @State private var saving = false
    @FocusState private var queryFocused: Bool
    @FocusState private var zipFocused: Bool
    @Environment(\.corePalette) private var palette

    public init(
        title: String = "Where do you work?",
        message: String = CoreAreaSetupView.defaultMessage,
        initial: CoreArea? = nil,
        saveTitle: String = "Save",
        onSave: @escaping @MainActor (CoreArea) async throws -> Void,
        onSkip: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.saveTitle = saveTitle
        self.onSave = onSave
        self.onSkip = onSkip
        _picked = State(initialValue: initial)
        _query = State(initialValue: initial?.title ?? "")
        _zipText = State(initialValue: initial?.zip ?? "")
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CoreSpace.s5) {
                VStack(alignment: .leading, spacing: CoreSpace.s2) {
                    Text(title)
                        .coreFont(22, .semibold)
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .coreFont(15)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                CoreInput(
                    label: "City, ZIP or address",
                    text: $query,
                    placeholder: "Charlotte, NC or 28205",
                    help: "Pick a match, or type a 5-digit ZIP.",
                    identifier: "core.area.search",
                    contentType: .addressCityAndState,
                    capitalization: .words,
                    autocorrect: false,
                    submit: .search,
                    isFocused: $queryFocused
                )
                .onChange(of: query) { _, newValue in
                    guard newValue != picked?.title else { return }
                    picked = nil
                    errorText = nil
                    search.update(newValue)
                }

                if resolving {
                    ProgressView()
                        .tint(palette.accent)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Looking up the place")
                } else if picked == nil, !search.suggestions.isEmpty {
                    CoreListGroup {
                        ForEach(search.suggestions) { suggestion in
                            CoreListRow(
                                title: suggestion.title,
                                meta: suggestion.subtitle.isEmpty ? nil : suggestion.subtitle,
                                action: { choose(suggestion) }
                            )
                        }
                    }
                } else if picked == nil, search.failed, CoreArea.normalizedZip(query) == nil {
                    CoreInlineMessage(.warning, "Search isn't answering right now. Type a 5-digit ZIP instead.")
                }

                if let picked {
                    CoreCard {
                        Label {
                            Text(picked.title)
                                .coreFont(16, .semibold)
                                .foregroundStyle(palette.text)
                        } icon: {
                            Image(systemName: "mappin.and.ellipse")
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if picked.zip.isEmpty {
                        CoreInput(
                            label: "ZIP code",
                            text: $zipText,
                            placeholder: "28205",
                            help: "This place has more than one ZIP. Enter the one you work in most.",
                            identifier: "core.area.zip",
                            contentType: .postalCode,
                            keyboard: .numberPad,
                            capitalization: .never,
                            autocorrect: false,
                            isFocused: $zipFocused
                        )
                    }
                }

                VStack(spacing: CoreSpace.s3) {
                    CoreButton(title: saveTitle, expands: true, isLoading: saving, identifier: "core.area.save") {
                        save()
                    }
                    .disabled(candidate == nil || resolving)
                    if let errorText {
                        CoreInlineMessage(.error, errorText)
                    }
                    if let onSkip {
                        CoreButton(title: "Not now", role: .quiet, expands: true, identifier: "core.area.skip") {
                            onSkip()
                        }
                        .disabled(saving)
                    }
                }

                Text(CoreAreaSetupView.footer)
                    .coreFont(13)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, CoreSpace.s4)
            .padding(.vertical, CoreSpace.s6)
        }
        .scrollDismissesKeyboard(.interactively)
        .coreScreen()
    }

    /// What Save would send: the picked place with a ZIP, or a typed ZIP on its own.
    private var candidate: CoreArea? {
        CoreArea.candidate(picked: picked, zipText: zipText, query: query)
    }

    private func choose(_ suggestion: CoreAreaSearch.Suggestion) {
        errorText = nil
        resolving = true
        queryFocused = false
        Task {
            do {
                if let area = try await search.resolve(suggestion) {
                    picked = area
                    zipText = area.zip
                    query = area.title
                    search.clear()
                    if area.zip.isEmpty { zipFocused = true }
                } else {
                    errorText = "That place couldn't be found. Try a ZIP."
                }
            } catch {
                errorText = CoreAreaSetupView.message(for: error)
            }
            resolving = false
        }
    }

    private func save() {
        guard let area = candidate else { return }
        errorText = nil
        saving = true
        Task {
            do {
                try await onSave(area)
            } catch {
                errorText = CoreAreaSetupView.message(for: error)
            }
            saving = false
        }
    }

    static func message(for error: Error) -> String {
        if let failure = error as? CoreHomeMarketClient.Failure { return failure.message }
        if error is URLError { return "Check your connection and try again." }
        return "That didn't work. Try again, or type a 5-digit ZIP."
    }
}
#endif
