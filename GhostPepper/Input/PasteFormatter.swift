import AppKit
import NaturalLanguage

/// The text on either side of the cursor (or selection) in the field being pasted into.
struct CursorContext: Equatable {
    let textBefore: String
    let textAfter: String
}

/// Adjusts a transcription so it fits where it is about to be pasted.
enum PasteFormatter {
    static let defaultNoFinalPeriodApplications = [
        PasteTargetApplication(bundleIdentifier: "com.apple.MobileSMS", displayName: "Messages"),
        PasteTargetApplication(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack"),
        PasteTargetApplication(bundleIdentifier: "com.hnc.Discord", displayName: "Discord"),
        PasteTargetApplication(bundleIdentifier: "net.whatsapp.WhatsApp", displayName: "WhatsApp"),
        PasteTargetApplication(bundleIdentifier: "ru.keepcoder.Telegram", displayName: "Telegram"),
        PasteTargetApplication(bundleIdentifier: "com.tdesktop.Telegram", displayName: "Telegram Desktop"),
        PasteTargetApplication(bundleIdentifier: "org.whispersystems.signal-desktop", displayName: "Signal")
    ]

    /// Terminals expose the whole screen as their text, so what precedes the cursor says nothing about the sentence.
    static let terminalBundleIdentifiers: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm"
    ]

    /// - Parameters:
    ///   - context: Text around the cursor, or `nil` to leave capitalization alone.
    ///   - dropFinalPeriod: Whether the destination app is one where messages end without a period.
    ///   - preservedTerms: Terms whose capitalization must never change.
    static func format(
        _ text: String,
        context: CursorContext?,
        dropFinalPeriod: Bool,
        preservedTerms: [String] = [],
        isOrdinaryWord: (String) -> Bool = PasteFormatter.isOrdinaryWord,
        isName: (String) -> Bool = PasteFormatter.startsWithName
    ) -> String {
        var result = text

        if let context {
            switch sentencePosition(after: context.textBefore) {
            case .start:
                result = capitalizingFirstWord(of: result)
            case .middle:
                result = lowercasingFirstWord(
                    of: result,
                    preservedTerms: preservedTerms,
                    isOrdinaryWord: isOrdinaryWord,
                    isName: isName
                )
            case .unknown:
                break
            }
        }

        if dropFinalPeriod || context.map({ continuesSentence($0.textAfter) }) == true {
            result = removingFinalPeriod(from: result)
        }

        return result
    }

    private enum SentencePosition {
        case start
        case middle
        case unknown
    }

    private static func sentencePosition(after textBefore: String) -> SentencePosition {
        var preceding = Substring(textBefore)
        while let last = preceding.last, last.isWhitespace, !last.isNewline {
            preceding.removeLast()
        }

        guard let last = preceding.last, !last.isNewline else {
            return .start
        }

        if last.isLetter || last.isNumber || ",;:".contains(last) {
            return .middle
        }

        // Look past closing quotes and brackets for the sentence terminator.
        while let closer = preceding.last, "\"'”’)]".contains(closer) {
            preceding.removeLast()
        }

        if let terminator = preceding.last, ".?!…".contains(terminator) {
            return .start
        }

        return .unknown
    }

    private static func continuesSentence(_ textAfter: String) -> Bool {
        guard let next = textAfter.first(where: { $0 != " " && $0 != "\t" }) else {
            return false
        }

        return next.isLowercase || next.isNumber || ",;:.?!".contains(next)
    }

    private static func firstWord(of text: String) -> Substring {
        text.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
    }

    private static func capitalizingFirstWord(of text: String) -> String {
        let word = firstWord(of: text)
        // Leave words with their own casing, such as "iPhone".
        guard let first = word.first, word.allSatisfy({ !$0.isUppercase }) else {
            return text
        }

        return first.uppercased() + text.dropFirst()
    }

    private static func lowercasingFirstWord(
        of text: String,
        preservedTerms: [String],
        isOrdinaryWord: (String) -> Bool,
        isName: (String) -> Bool
    ) -> String {
        let word = firstWord(of: text)
        guard let first = word.first,
              first.isUppercase,
              !word.dropFirst().contains(where: \.isUppercase),
              word != "I",
              !word.hasPrefix("I'"),
              !word.hasPrefix("I’"),
              !preservedTerms.contains(where: {
                  firstWord(of: $0).caseInsensitiveCompare(word) == .orderedSame
              }),
              isOrdinaryWord(word.lowercased()),
              !isName(text) else {
            return text
        }

        return first.lowercased() + text.dropFirst()
    }

    private static func removingFinalPeriod(from text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix("..") else {
            return text
        }

        // Keep the period that belongs to an abbreviation, such as "p.m." or "etc.".
        let lastWord = text.dropLast().split(whereSeparator: \.isWhitespace).last ?? ""
        guard !lastWord.contains("."), lastWord.lowercased() != "etc" else {
            return text
        }

        return String(text.dropLast())
    }

    /// Whether the dictionary accepts this word in lowercase. Most proper nouns are rejected.
    static func isOrdinaryWord(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(
            of: word,
            startingAt: 0,
            language: "en",
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        ).location == NSNotFound
    }

    /// Catches names the dictionary also accepts in lowercase, such as "Mark".
    static func startsWithName(_ text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let tag = tagger.tag(at: text.startIndex, unit: .word, scheme: .nameType).0
        return tag == .personalName || tag == .placeName || tag == .organizationName
    }
}
