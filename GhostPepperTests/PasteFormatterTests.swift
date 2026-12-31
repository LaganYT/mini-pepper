import XCTest
@testable import GhostPepper

final class PasteFormatterTests: XCTestCase {
    private func format(
        _ text: String,
        before: String? = nil,
        after: String = "",
        isChat: Bool = false,
        preservedTerms: [String] = []
    ) -> String {
        PasteFormatter.format(
            text,
            context: before.map { CursorContext(textBefore: $0, textAfter: after) },
            isChat: isChat,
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
        XCTAssertEqual(format("On my way. See you.", isChat: true), "On my way, see you")
        for text in ["Ready?", "Yes!", "Well...", "Meet at 4 p.m.", "Pens, paper, etc."] {
            XCTAssertEqual(format(text, isChat: true), text)
        }
        XCTAssertEqual(format("See you."), "See you.")
    }

    func testDropsPeriodWhenInsertingInsideASentence() {
        XCTAssertEqual(format("Very.", before: "a ", after: " good idea"), "very")
        XCTAssertEqual(format("Done.", before: "", after: " Next one."), "Done.")
        XCTAssertEqual(format("Done.", before: "", after: "\nlater"), "Done.")
    }

    func testLightensPunctuationInChat() {
        let text = "Hey, are you still on? I'm gonna grab food, then hop back in."
        XCTAssertEqual(format(text, isChat: true), "Hey are you still on? I'm gonna grab food then hop back in")
        XCTAssertEqual(format(text), text)
        XCTAssertEqual(format("Sure; that costs 1,000.", isChat: true), "Sure that costs 1,000")
    }

    func testJoinsChatSentencesWithCommas() {
        let text = "Bro, go to bed. You're starting to act like me."
        XCTAssertEqual(format(text, isChat: true), "Bro go to bed, you're starting to act like me")
        XCTAssertEqual(format(text), text)
        XCTAssertEqual(format("I tried. But it broke.", isChat: true), "I tried but it broke")
        XCTAssertEqual(format("It works. I checked.", isChat: true), "It works, I checked")
        for kept in ["Ask Dr. Smith", "Meet at 4 p.m. Tuesday", "Wait... What", "1. Eggs", "Really? Yes"] {
            XCTAssertEqual(format(kept, isChat: true), kept)
        }
    }

    func testRecasesAbbreviations() {
        for text in ["Brb", "BRB", "B.R.B.", "B R B", "brb"] {
            XCTAssertEqual(format(text, isChat: true), "brb", text)
            XCTAssertEqual(format(text, before: ""), "BRB", text)
        }
        XCTAssertEqual(format("That was wild, LOL.", isChat: true), "That was wild lol")
        XCTAssertEqual(format("I said b.r.b. Then I left."), "I said BRB. Then I left.")
    }

    func testLeavesAbbreviationLookalikesAlone() {
        for text in ["See example.com/lol", "Open lol.txt", "Ask @idk", "A lollipop"] {
            XCTAssertEqual(format(text, isChat: true), text)
        }
        XCTAssertEqual(format("Ask Imo", preservedTerms: ["Imo"]), "Ask Imo")
    }

    func testCursorContextSplitsAroundSelectionInUTF16Units() {
        XCTAssertEqual(
            FocusedElementLocator.cursorContext(value: "🌶 hot sauce", selection: CFRange(location: 3, length: 3)),
            CursorContext(textBefore: "🌶 ", textAfter: " sauce")
        )
        XCTAssertNil(FocusedElementLocator.cursorContext(value: "hi", selection: CFRange(location: 5, length: 0)))
    }
}
