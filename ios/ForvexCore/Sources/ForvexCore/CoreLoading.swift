import SwiftUI

// Loading and error states for content that arrives late. The rule (docs/DESIGN_SYSTEM.md,
// "Patterns"): past half a second, show where the content will be; if it fails, say what
// happened beside it and offer the retry.

/// A placeholder bar or circle that breathes slowly. Still when Reduce Motion is on. Hidden
/// from VoiceOver: put the words on the container (`CoreLoadingState` does this).
public struct CoreSkeleton: View {
    private let width: CGFloat?
    private let height: CGFloat
    private let circle: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.corePalette) private var palette
    @State private var bright = false

    public init(width: CGFloat? = nil, height: CGFloat = 8, circle: Bool = false) {
        self.width = width
        self.height = height
        self.circle = circle
    }

    public var body: some View {
        Group {
            if circle {
                Circle()
                    .fill(fill)
                    .frame(width: 44, height: 44)
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(fill)
                    .frame(width: width, height: height)
                    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                bright = true
            }
        }
        .accessibilityHidden(true)
    }

    private var fill: Color {
        bright && !reduceMotion ? palette.surface2 : palette.surface
    }
}

/// Rows of skeletons shaped like `CoreListRow` with a leading circle.
public struct CoreSkeletonRows: View {
    private let count: Int

    public init(count: Int = 3) {
        self.count = count
    }

    public var body: some View {
        VStack(spacing: 8) {
            ForEach(0..<max(count, 0), id: \.self) { _ in
                HStack(spacing: 12) {
                    CoreSkeleton(circle: true)
                    VStack(alignment: .leading, spacing: 8) {
                        CoreSkeleton(width: 160, height: 8)
                        CoreSkeleton(width: 96, height: 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
            }
        }
    }
}

/// What a screen shows while its content loads, fails, or turns out empty.
public enum CoreLoadPhase: Equatable, Sendable {
    case loading
    case failed(String)
    case empty
    case loaded

    /// Whether this phase, after waiting `elapsed` seconds, should draw its skeleton yet. Loads
    /// under half a second draw nothing, so quick screens don't flash.
    public func showsSkeleton(after elapsed: TimeInterval) -> Bool {
        self == .loading && elapsed >= CoreLoadPhase.skeletonDelay
    }

    /// How long a load waits before its skeleton appears.
    public static let skeletonDelay: TimeInterval = 0.5
}

/// One container for the four phases: skeleton rows after half a second, the error with a retry,
/// the empty state, or the content. `label` names what is loading for VoiceOver ("Loading deals").
public struct CoreLoadingState<Content: View, Empty: View>: View {
    private let phase: CoreLoadPhase
    private let label: String
    private let rows: Int
    private let retry: (() -> Void)?
    private let empty: Empty
    private let content: Content

    @State private var waited = false

    public init(
        phase: CoreLoadPhase,
        label: String,
        rows: Int = 3,
        retry: (() -> Void)? = nil,
        @ViewBuilder empty: () -> Empty,
        @ViewBuilder content: () -> Content
    ) {
        self.phase = phase
        self.label = label
        self.rows = rows
        self.retry = retry
        self.empty = empty()
        self.content = content()
    }

    public var body: some View {
        switch phase {
        case .loading:
            Group {
                if waited {
                    CoreSkeletonRows(count: rows)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .task {
                try? await Task.sleep(nanoseconds: UInt64(CoreLoadPhase.skeletonDelay * 1_000_000_000))
                waited = true
            }
            .onDisappear { waited = false }
        case .failed(let message):
            CoreErrorState(message: message, retry: retry)
        case .empty:
            empty
        case .loaded:
            content
        }
    }
}

/// A load that failed: what happened, in the owner's words, and a retry when one can help.
public struct CoreErrorState: View {
    private let message: String
    private let retry: (() -> Void)?

    public init(message: String, retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CoreInlineMessage(.error, message, isBanner: true)
            if let retry {
                CoreButton(title: "Try again", systemImage: "arrow.clockwise", role: .secondary, action: retry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
