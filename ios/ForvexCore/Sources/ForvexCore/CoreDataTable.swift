import SwiftUI

// A compact, sortable table for numbers that compare across rows (scores, comps, line items).
// It scrolls sideways when the columns are wider than the screen. Lists of things to open use
// `CoreListRow` instead.

/// One cell's content.
public enum CoreTableValue: Hashable, Sendable {
    case text(String, mono: Bool = false)
    case badge(String, CoreBadge.Tone)
}

/// A column: id, caps header, fixed width, and whether it holds numbers (right-aligned, mono).
public struct CoreTableColumn: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let width: CGFloat
    public let numeric: Bool

    public init(id: String, title: String, width: CGFloat, numeric: Bool = false) {
        self.id = id
        self.title = title
        self.width = width
        self.numeric = numeric
    }
}

/// A row: id and one value per column, in column order. Missing cells show an em dash.
public struct CoreTableRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let cells: [CoreTableValue]

    public init(id: String, cells: [CoreTableValue]) {
        self.id = id
        self.cells = cells
    }

    /// The value for column `index`, or the em dash placeholder.
    public func cell(at index: Int) -> CoreTableValue {
        index >= 0 && index < cells.count ? cells[index] : .text("—", mono: true)
    }
}

/// Tapping a header calls `onSort` with its column id; the sorted column shows ▲ or ▼ and
/// VoiceOver reads the direction. The app sorts the rows.
public struct CoreDataTable: View {
    private let columns: [CoreTableColumn]
    private let rows: [CoreTableRow]
    private let sortColumn: String?
    private let ascending: Bool
    private let onSort: (String) -> Void

    @Environment(\.corePalette) private var palette

    public init(
        columns: [CoreTableColumn],
        rows: [CoreTableRow],
        sortColumn: String? = nil,
        ascending: Bool = true,
        onSort: @escaping (String) -> Void = { _ in }
    ) {
        self.columns = columns
        self.rows = rows
        self.sortColumn = sortColumn
        self.ascending = ascending
        self.onSort = onSort
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header
                ForEach(rows) { row in
                    rowView(row)
                    Rectangle()
                        .fill(palette.border)
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
            }
            .frame(minWidth: columns.map(\.width).reduce(0, +))
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                Button {
                    onSort(column.id)
                } label: {
                    HStack(spacing: 4) {
                        if column.numeric { Spacer(minLength: 0) }
                        Text(column.title)
                            .coreCaps()
                            .lineLimit(1)
                        if sortColumn == column.id {
                            Text(ascending ? "▲" : "▼")
                                .coreFont(11, .semibold)
                                .accessibilityHidden(true)
                        }
                        if !column.numeric { Spacer(minLength: 0) }
                    }
                    .foregroundStyle(palette.textTertiary)
                    .frame(width: column.width, alignment: column.numeric ? .trailing : .leading)
                    .frame(minHeight: CoreTap.minimum)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.headerLabel(column, sortColumn: sortColumn, ascending: ascending))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 1)
        }
    }

    private func rowView(_ row: CoreTableRow) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                cell(row.cell(at: index), column: column)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func cell(_ value: CoreTableValue, column: CoreTableColumn) -> some View {
        HStack {
            if column.numeric { Spacer(minLength: 0) }
            switch value {
            case .text(let text, let mono):
                Text(text)
                    .coreFont(13, .medium)
                    .fontDesign(mono || column.numeric ? .monospaced : .default)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
            case .badge(let text, let tone):
                CoreBadge(text: text, tone: tone)
            }
            if !column.numeric { Spacer(minLength: 0) }
        }
        .frame(width: column.width, alignment: column.numeric ? .trailing : .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
    }

    /// The VoiceOver label for a header: its title, plus the direction when it is sorted.
    public static func headerLabel(_ column: CoreTableColumn, sortColumn: String?, ascending: Bool) -> String {
        guard sortColumn == column.id else { return column.title }
        return "\(column.title), sorted \(ascending ? "ascending" : "descending")"
    }
}
