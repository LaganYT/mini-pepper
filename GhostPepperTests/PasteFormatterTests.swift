import XCTest
@testable import GhostPepper

final class PasteFormatterTests: XCTestCase {
    private func format(
        _ text: String,
        before: String? = nil,
        after: String = "",
        dropFinalPeriod: Bool = false,
        preservedTerms: [String] = []
    ) -> String {
        PasteFormatter.format(
            text,
            context: before.map { CursorContext(textBefore: $0, textAfter: after) },
            dropFinalPeriod: dropFinalPeriod,
            preservedTerms: preservedTerms
        )
    }

    func testCapitalizesAtSentenceStart() {
        for before in ["", "Done. ", "Really? ", "He said \"go.\" ", "First line\n"] {
            XCTAssertEqual(format("the plan", before: before), "The plan", before)
        }
        XCTAssertEqual(format("iPhone works", before: ""), "iPhone works")
    }

    func testLowercasesMidSentence() {
        for before in ["I think ", "Well, ", "Note: ", "version 2 "] {
            XCTAssertEqual(format("The plan", before: before), "the plan", before)
        }
    }

    func testKeepsCapitalsThatBelongToTheWord() {
        for text in ["I agree", "I'm here", "API access", "Tuesday works", "John is coming over"] {
            XCTAssertEqual(format(text, before: "and "), text)
        }
        XCTAssertEqual(format("Will do", before: "and ", preservedTerms: ["Will"]), "Will do")
    }

    func testLeavesCapitalizationWhenPositionIsUnclear() {
        XCTAssertEqual(format("The plan"), "The plan")
        XCTAssertEqual(format("The plan", before: "- "), "The plan")
        XCTAssertEqual(format("The plan", before: "("), "The plan")
    }

    func testDropsOnlyASingleFinalPeriod() {
        XCTAssertEqual(format("On my way. See you.", dropFinalPeriod: true), "On my way. See you")
        for text in ["Ready?", "Yes!", "Well...", "Meet at 4 p.m.", "Pens, paper, etc."] {
            XCTAssertEqual(format(text, dropFinalPeriod: true), text)
        }
        XCTAssertEqual(format("See you."), "See you.")
    }

    func testDropsPeriodWhenInsertingInsideASentence() {
        XCTAssertEqual(format("Very.", before: "a ", after: " good idea"), "very")
        XCTAssertEqual(format("Done.", before: "", after: " Next one."), "Done.")
        XCTAssertEqual(format("Done.", before: "", after: "\nlater"), "Done.")
    }

    func testCursorContextSplitsAroundSelectionInUTF16Units() {
        XCTAssertEqual(
            FocusedElementLocator.cursorContext(value: "🌶 hot sauce", selection: CFRange(location: 3, length: 3)),
            CursorContext(textBefore: "🌶 ", textAfter: " sauce")
        )
        XCTAssertNil(FocusedElementLocator.cursorContext(value: "hi", selection: CFRange(location: 5, length: 0)))
    }
}
