import CoreGraphics
import Foundation

struct PostPasteLearningObservation: Equatable, Sendable {
    let text: String
}

final class PostPasteLearningCoordinator {
    typealias Scheduler = @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
    typealias Revisit = @Sendable (PasteSession) async -> PostPasteLearningObservation?

    static let observationWindow: TimeInterval = 60
    static let pollInterval: TimeInterval = 0.5
    /// How long an edited field has to stay unchanged before the edit counts as finished.
    static let quiescencePeriod: TimeInterval = 5
    private static let maximumReplacementWordCount = 2
    private static let maximumReplacementsPerPaste = 3
    private static let maximumPollCount = Int(observationWindow / pollInterval) + 1
    private static let requiredStablePollCount = Int(quiescencePeriod / pollInterval)
    /// Polls in a row without the edited text, after which it was probably sent or left behind.
    private static let maximumMissedPollCount = 2

    var learningEnabled: Bool
    var onLearnedCorrection: ((MisheardReplacement) -> Void)?

    private let correctionStore: CorrectionStore
    private let scheduler: Scheduler
    private let revisit: Revisit


    init(
        correctionStore: CorrectionStore,
        learningEnabled: Bool = true,
        scheduler: @escaping Scheduler = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        },
        revisit: @escaping Revisit
    ) {
        self.correctionStore = correctionStore
        self.learningEnabled = learningEnabled
        self.scheduler = scheduler
        self.revisit = revisit
    }

    func handlePaste(_ session: PasteSession) {
        guard learningEnabled else {
            return
        }

        schedulePoll(
            for: session,
            progress: LearningProgress(baselineText: Self.baseline(session.focusedElementText, for: session)),
            delay: 0
        )
    }

    /// A field only becomes the baseline once the paste shows up in it. Some apps update it late.
    private static func baseline(_ text: String?, for session: PasteSession) -> String? {
        guard let text = normalizedText(text),
              containsWordSequence(cores(in: session.pastedText), in: cores(in: text)) else {
            return nil
        }

        return text
    }

    private func schedulePoll(for session: PasteSession, progress: LearningProgress, delay: TimeInterval) {
        scheduler(delay) {
            Task {
                await self.poll(session: session, progress: progress)
            }
        }
    }

    private func poll(session: PasteSession, progress: LearningProgress) async {
        guard learningEnabled else {
            return
        }

        var nextProgress = progress
        nextProgress.completedPollCount += 1
        let observedText = Self.normalizedText(await revisit(session)?.text)

        if let baselineText = nextProgress.baselineText {
            // Sending the message empties the field or swaps in a placeholder. Keep the last edit instead.
            if let observedText, Self.isEdit(of: baselineText, observedText) {
                nextProgress.missedPollCount = 0
                if observedText == nextProgress.latestText {
                    nextProgress.stablePollCount += 1
                } else {
                    nextProgress.latestText = observedText
                    nextProgress.stablePollCount = 0
                }
            } else {
                nextProgress.missedPollCount += 1
            }
        } else {
            nextProgress.baselineText = Self.baseline(observedText, for: session)
        }

        if let baselineText = nextProgress.baselineText,
           let latestText = nextProgress.latestText,
           latestText != baselineText,
           nextProgress.stablePollCount >= Self.requiredStablePollCount
            || nextProgress.missedPollCount >= Self.maximumMissedPollCount
            || nextProgress.completedPollCount >= Self.maximumPollCount {
            await learn(from: baselineText, to: latestText, pastedText: session.pastedText)
            return
        }

        if nextProgress.completedPollCount >= Self.maximumPollCount {
            return
        }

        schedulePoll(for: session, progress: nextProgress, delay: Self.pollInterval)
    }

    private func learn(from baselineText: String, to observedText: String, pastedText: String) async {
        let replacements = Self.inferredReplacements(
            from: baselineText,
            to: observedText,
            constrainedTo: pastedText
        )

        await MainActor.run {
            for replacement in replacements where self.learningEnabled {
                self.store(replacement)
            }
        }
    }

    private func store(_ replacement: MisheardReplacement) {
        correctionStore.appendCommonlyMisheard(replacement)
        onLearnedCorrection?(replacement)
    }

    /// The words the user retyped, such as two separate names fixed in one sentence.
    static func inferredReplacements(
        from original: String,
        to observed: String,
        constrainedTo pastedText: String
    ) -> [MisheardReplacement] {
        let originalWords = cores(in: original)
        let observedWords = cores(in: observed)
        let difference = observedWords.difference(from: originalWords)
        let removed = Set(difference.removals.map(offset))
        let inserted = Set(difference.insertions.map(offset))
        let unchangedCount = originalWords.count - removed.count
        let pastedWords = cores(in: pastedText)

        var replacements: [MisheardReplacement] = []
        var originalIndex = 0
        var observedIndex = 0
        while originalIndex < originalWords.count || observedIndex < observedWords.count {
            var wrong: [String] = []
            var right: [String] = []
            while removed.contains(originalIndex) {
                wrong.append(originalWords[originalIndex])
                originalIndex += 1
            }
            while inserted.contains(observedIndex) {
                right.append(observedWords[observedIndex])
                observedIndex += 1
            }

            if wrong.isEmpty && right.isEmpty {
                originalIndex += 1
                observedIndex += 1
                continue
            }

            let replacement = MisheardReplacement(
                wrong: wrong.joined(separator: " "),
                right: right.joined(separator: " ")
            )
            if (1...maximumReplacementWordCount).contains(wrong.count),
               (1...maximumReplacementWordCount).contains(right.count),
               replacement.wrong.caseInsensitiveCompare(replacement.right) != .orderedSame,
               containsWordSequence(wrong, in: pastedWords),
               // With no surrounding words to anchor it, only a similar spelling counts as a fix.
               unchangedCount > 0 || spellingSimilarity(replacement.wrong, replacement.right) >= 0.5 {
                replacements.append(replacement)
            }
        }

        // Keeping less than half of the text is a rewrite, not a set of fixes.
        guard unchangedCount == 0 || unchangedCount * 2 >= originalWords.count,
              replacements.count <= maximumReplacementsPerPaste else {
            return []
        }

        return replacements
    }

    /// Whether `observed` is still the baseline text, possibly part way through a fix.
    private static func isEdit(of baseline: String, _ observed: String) -> Bool {
        let original = cores(in: baseline)
        let current = cores(in: observed)
        let unchangedCount = original.count - current.difference(from: original).removals.count

        if unchangedCount == 0 {
            return original.count <= maximumReplacementWordCount
                && current.count <= maximumReplacementWordCount
                && spellingSimilarity(baseline, observed) >= 0.5
        }

        return unchangedCount * 2 >= original.count
            && abs(current.count - original.count) <= maximumReplacementWordCount * maximumReplacementsPerPaste
    }

    private static func offset(_ change: CollectionDifference<String>.Change) -> Int {
        switch change {
        case .insert(let offset, _, _), .remove(let offset, _, _):
            return offset
        }
    }

    /// From 0 to 1: the share of characters the two have in common, in order.
    private static func spellingSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let left = Array(lhs.lowercased())
        let right = Array(rhs.lowercased())
        let longest = max(left.count, right.count)
        guard longest > 0 else {
            return 0
        }

        return Double(left.count - right.difference(from: left).removals.count) / Double(longest)
    }

    private static func normalizedText(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        return text
    }

    /// Words without their surrounding punctuation, so that fixing "roll." teaches "roll".
    private static func cores(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    private static func containsWordSequence(_ needle: [String], in haystack: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else {
            return false
        }

        return (0...(haystack.count - needle.count)).contains { start in
            zip(haystack[start...], needle).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
        }
    }
}

private struct LearningProgress: Sendable {
    var baselineText: String?
    var latestText: String?
    var stablePollCount = 0
    var missedPollCount = 0
    var completedPollCount = 0
}

enum PostPasteLearningObservationProvider {
    static func captureObservation(
        for session: PasteSession,
        locator: FocusedElementLocator = FocusedElementLocator()
    ) async -> PostPasteLearningObservation? {
        let currentBundleIdentifier = locator.frontmostApplicationBundleIdentifier()
        let currentWindow = locator.frontmostWindowReference()
        let currentFocusedFrame = locator.focusedElementFrame()

        guard isEligibleObservation(
                for: session,
                currentBundleIdentifier: currentBundleIdentifier,
                currentWindowReference: currentWindow,
                currentFocusedFrame: currentFocusedFrame
              ),
              let text = locator.focusedElementText(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return PostPasteLearningObservation(text: text)
    }

    static func isEligibleObservation(
        for session: PasteSession,
        currentBundleIdentifier: String?,
        currentWindowReference: FrontmostWindowReference?,
        currentFocusedFrame: CGRect?
    ) -> Bool {
        _ = currentWindowReference
        _ = currentFocusedFrame
        return currentBundleIdentifier == session.frontmostAppBundleIdentifier
    }
}
