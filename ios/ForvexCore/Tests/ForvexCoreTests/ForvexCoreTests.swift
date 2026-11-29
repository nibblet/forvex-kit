import SwiftUI
import Testing
@testable import ForvexCore

@Suite("Account initials")
struct AccountInitialsTests {
    @Test("Two words of a name give two letters", arguments: [
        ("Paul Cobb", "PC"),
        ("paul cobb", "PC"),
        ("Mary Ann Smith", "MA"),
        ("  Paul   Cobb ", "PC"),
    ])
    func name(_ name: String, _ expected: String) {
        #expect(AccountInitials.of(name: name, email: "x@y.com") == expected)
    }

    @Test("One word gives one letter")
    func oneWord() {
        #expect(AccountInitials.of(name: "Paul", email: nil) == "P")
    }

    @Test("With no name, the email's local part splits on . _ - +", arguments: [
        ("paul.cobb@example.com", "PC"),
        ("paul_cobb@example.com", "PC"),
        ("paul-cobb@example.com", "PC"),
        ("paul+ops@example.com", "PO"),
        ("paul@example.com", "P"),
    ])
    func email(_ email: String, _ expected: String) {
        #expect(AccountInitials.of(name: nil, email: email) == expected)
        #expect(AccountInitials.of(name: "  ", email: email) == expected)
    }

    @Test("Nothing to go on gives a question mark")
    func nothing() {
        #expect(AccountInitials.of(name: nil, email: nil) == "?")
        #expect(AccountInitials.of(name: "", email: "@example.com") == "?")
    }
}

@Suite("Type scale")
struct TypeScaleTests {
    @Test("Design sizes map to the nearest system text style", arguments: [
        (11, Font.TextStyle.caption2),
        (13, .footnote),
        (15, .subheadline),
        (17, .body),
        (22, .title2),
        (34, .largeTitle),
    ] as [(CGFloat, Font.TextStyle)])
    func style(_ size: CGFloat, _ expected: Font.TextStyle) {
        #expect(CoreType.textStyle(for: size) == expected)
    }
}
