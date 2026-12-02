import SwiftUI
import Testing
@testable import ForvexCore

@Suite("Pipeline colours")
struct CorePipelineTests {
    static let hues: [CoreHue] = [
        .slate, .sky, .teal, .amber, .cyan, .indigo, .violet, .pink, .green, .gray, .blue, .purple,
    ]

    @Test("Every hue reads at 4.5:1 on its own tint, over every surface", arguments: hues)
    func contrast(_ hue: CoreHue) {
        // Dark: the canvas and the see-through card over it (about #131517).
        for surface: UInt32 in [0x080A0C, 0x131517] {
            let tint = CoreContrast.over(hue.dark, surface, opacity: CoreHue.tintOpacity(.dark))
            #expect(CoreContrast.ratio(hue.dark, tint) >= 4.5)
        }
        // Light: the canvas and the white card.
        for surface: UInt32 in [0xF6F7F7, 0xFFFFFF] {
            let tint = CoreContrast.over(hue.light, surface, opacity: CoreHue.tintOpacity(.light))
            #expect(CoreContrast.ratio(hue.light, tint) >= 4.5)
        }
    }

    @Test("Stage keys, Run's and the older names alike")
    func stages() {
        #expect(CoreStageHue.of("lead") == .slate)
        #expect(CoreStageHue.of("contract") == CoreStageHue.of("Under Contract"))
        #expect(CoreStageHue.of("closed") == CoreStageHue.of("INVENTORY"))
        #expect(CoreStageHue.of("sold") == CoreStageHue.of("rented"))
        #expect(CoreStageHue.of("lost") == .gray)
        #expect(CoreStageHue.of("something new") == .slate)
    }

    @Test("Board stages are told apart")
    func distinct() {
        let board = ["lead", "offer", "contract", "closed", "rehab", "listed", "pending", "sold", "lost"]
        #expect(Set(board.map(CoreStageHue.of)).count == board.count)
    }

    @Test("Engine and Run strategy keys share a colour")
    func strategies() {
        #expect(CoreStrategyHue.of("retail_flip") == CoreStrategyHue.of("flip"))
        #expect(CoreStrategyHue.of("assignment") == CoreStrategyHue.of("wholesale"))
        #expect(CoreStrategyHue.of("undecided") == .slate)
        let shown = ["retail_flip", "assignment", "rental", "brrrr", "seller_financing", "wholetail"]
        #expect(Set(shown.map(CoreStrategyHue.of)).count == shown.count)
    }

    @Test("The palette picks the step for its scheme")
    func scheme() {
        #expect(CorePalette.dark.scheme == .dark)
        #expect(CorePalette.light.scheme == .light)
    }
}
