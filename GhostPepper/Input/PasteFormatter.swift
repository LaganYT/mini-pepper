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
    ///   - isChat: Whether the destination is a chat app, where punctuation is lighter and abbreviations are lowercase.
    ///   - appliesEnglishRules: Off where sentence joining and abbreviations should not apply, such as terminals.
    ///   - preservedTerms: Terms whose capitalization must never change.
    static func format(
        _ text: String,
        context: CursorContext?,
        isChat: Bool,
        appliesEnglishRules: Bool = true,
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

        if isChat {
            result = lighteningPunctuation(of: result)
            if appliesEnglishRules {
                result = joiningSentences(
                    in: result,
                    preservedTerms: preservedTerms,
                    isOrdinaryWord: isOrdinaryWord,
                    isName: isName
                )
            }
        }

        if isChat || context.map({ continuesSentence($0.textAfter) }) == true {
            result = removingFinalPeriod(from: result)
        }

        // Last, so that sentence capitalization cannot turn "brb" into "Brb".
        if appliesEnglishRules {
            result = recasingAbbreviations(in: result, lowercase: isChat, preservedTerms: preservedTerms)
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

    /// Abbreviations that are not also ordinary words, so recasing them is safe.
    private static let chatAbbreviations = [
        "afaik", "afk", "asap", "brb", "btw", "fyi", "gg", "gtg", "hbu", "idc", "idk", "iirc", "ikr",
        "imho", "imo", "irl", "istg", "lmao", "lmk", "lol", "ngl", "nvm", "omg", "omw", "rofl", "smh",
        "tbh", "ttyl", "wtf", "wyd"
    ]

    /// Drops the commas and semicolons a casual message would leave out.
    private static func lighteningPunctuation(of text: String) -> String {
        let optionalCommas = [
            // After an opening word: "Hey, are you there?"
            #"(?i)(^|[.?!]\s+)(hey|hi|hello|yo|okay|ok|so|well|yeah|yes|yep|no|nah|oh|actually|also|anyway|honestly|alright|sure|bro|bruh|dude|man), "#: "$1$2 ",
            // Before a joining word: "food, then"
            #"(?i), (?=(and|but|so|or|then|because|though|too|lol|lmao|tbh|ngl)\b)"#: " ",
            "; ": " "
        ]

        return optionalCommas.reduce(text) { result, rule in
            result.replacingOccurrences(of: rule.key, with: rule.value, options: .regularExpression)
        }
    }

    /// Runs chat sentences together with commas: "go to bed. You're late" becomes "go to bed, you're late".
    private static func joiningSentences(
        in text: String,
        preservedTerms: [String],
        isOrdinaryWord: (String) -> Bool,
        isName: (String) -> Bool
    ) -> String {
        // The lookbehinds keep the periods of abbreviations, initials, ellipses and list numbers.
        let pattern = #"(?<!\.)(?<!\b\p{L})(?<!\b(?i:mr|mrs|ms|dr|st|vs|jr|etc))(?<!(?m:^)\d{1,2})\. +(?=\p{Lu})"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }

        var result = text
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }

            let next = lowercasingFirstWord(
                of: String(result[range.upperBound...]),
                preservedTerms: preservedTerms,
                isOrdinaryWord: isOrdinaryWord,
                isName: isName
            )
            // No comma before a joining word, matching the rest of the casual style.
            let startsWithJoiner = ["and", "but", "so", "or", "then", "because"]
                .contains(String(firstWord(of: next)).lowercased())
            result = result[..<range.lowerBound] + (startsWithJoiner ? " " : ", ") + next
        }

        return result
    }

    /// Also joins abbreviations that were transcribed letter by letter, such as "B.R.B." or "B R B".
    private static func recasingAbbreviations(
        in text: String,
        lowercase: Bool,
        preservedTerms: [String]
    ) -> String {
        var result = text

        for abbreviation in chatAbbreviations
        where !preservedTerms.contains(where: { $0.caseInsensitiveCompare(abbreviation) == .orderedSame }) {
            let letters = abbreviation.map(String.init)
            let dotted = letters.map { $0 + #"\."# }.joined(separator: " ?")
            let spaced = letters.joined(separator: " ")
            // The lookarounds leave web addresses, paths and handles alone.
            let pattern = #"(?i)(?<![\w/.@#-])(?:"# + dotted + "|(?:" + spaced + "|" + abbreviation
                + #")(?![\w/@-]|\.\w))"#
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }

            let replacement = lowercase ? abbreviation : abbreviation.uppercased()
            let matches = expression.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: result) else { continue }

                // A dotted form's last period may also be the end of the sentence.
                let rest = result[range.upperBound...]
                let endsSentence = result[range].hasSuffix(".")
                    && rest.first == " " && rest.dropFirst().first?.isUppercase == true
                result.replaceSubrange(range, with: replacement + (endsSentence ? "." : ""))
            }
        }

        return result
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
