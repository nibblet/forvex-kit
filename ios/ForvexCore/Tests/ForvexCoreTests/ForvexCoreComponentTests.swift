import SwiftUI
import Testing
@testable import ForvexCore

@Suite("Choices")
struct CoreChoiceTests {
    let options = [CoreChoice(id: "a", title: "Alpha"), CoreChoice(id: "b", title: "Beta")]

    @Test("The selected id gives its title")
    func found() {
        #expect(CoreChoice.title(of: "b", in: options) == "Beta")
    }

    @Test("An unknown id gives an empty title")
    func missing() {
        #expect(CoreChoice.title(of: "z", in: options) == "")
    }
}

@Suite("Data table")
struct CoreDataTableTests {
    let score = CoreTableColumn(id: "score", title: "Score", width: 64, numeric: true)

    @Test("A missing cell shows the em dash")
    func missingCell() {
        let row = CoreTableRow(id: "1", cells: [.text("Ann")])
        #expect(row.cell(at: 0) == .text("Ann"))
        #expect(row.cell(at: 3) == .text("—", mono: true))
        #expect(row.cell(at: -1) == .text("—", mono: true))
    }

    @Test("The sorted header says its direction")
    func sortedLabel() {
        #expect(CoreDataTable.headerLabel(score, sortColumn: "score", ascending: true) == "Score, sorted ascending")
        #expect(CoreDataTable.headerLabel(score, sortColumn: "score", ascending: false) == "Score, sorted descending")
    }

    @Test("Other headers read only their title")
    func plainLabel() {
        #expect(CoreDataTable.headerLabel(score, sortColumn: "name", ascending: true) == "Score")
        #expect(CoreDataTable.headerLabel(score, sortColumn: nil, ascending: true) == "Score")
    }
}

@Suite("Load phase")
struct CoreLoadPhaseTests {
    @Test("A quick load draws no skeleton")
    func quick() {
        #expect(!CoreLoadPhase.loading.showsSkeleton(after: 0.2))
    }

    @Test("A slow load draws its skeleton from half a second")
    func slow() {
        #expect(CoreLoadPhase.loading.showsSkeleton(after: 0.5))
        #expect(CoreLoadPhase.loading.showsSkeleton(after: 3))
    }

    @Test("Other phases never draw a skeleton", arguments: [CoreLoadPhase.loaded, .empty, .failed("No network")])
    func otherPhases(_ phase: CoreLoadPhase) {
        #expect(!phase.showsSkeleton(after: 10))
    }
}
