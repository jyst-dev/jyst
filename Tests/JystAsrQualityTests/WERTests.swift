// WER helper unit tests. Run in default `swift test` (no env var
// gating) because they do not need the Parakeet model or any corpus —
// they are pure string math.

import Testing

@Suite("WER helper")
struct WERTests {
    @Test
    func identicalTranscriptsAreZero() {
        #expect(
            WER.compute(hypothesis: "the quick brown fox", reference: "the quick brown fox") == 0)
    }

    @Test
    func punctuationAndCaseAreIgnored() {
        #expect(
            WER.compute(
                hypothesis: "The quick, brown fox!",
                reference: "the quick brown fox"
            ) == 0)
    }

    @Test
    func substitutionCountsAsOneError() {
        // "the quick brown cat" vs "the quick brown fox" -> 1 sub / 4 words
        #expect(
            WER.compute(
                hypothesis: "the quick brown cat",
                reference: "the quick brown fox"
            ) == 0.25)
    }

    @Test
    func deletionCountsAsOneError() {
        // "the quick fox" vs "the quick brown fox" -> 1 del / 4 words
        #expect(
            WER.compute(
                hypothesis: "the quick fox",
                reference: "the quick brown fox"
            ) == 0.25)
    }

    @Test
    func insertionCountsAsOneError() {
        // "the quick very brown fox" vs "the quick brown fox" -> 1 ins / 4 words
        #expect(
            WER.compute(
                hypothesis: "the quick very brown fox",
                reference: "the quick brown fox"
            ) == 0.25)
    }

    @Test
    func emptyHypothesisIsAllDeletions() {
        // every reference word deleted -> WER 1.0
        #expect(
            WER.compute(
                hypothesis: "",
                reference: "the quick brown fox"
            ) == 1.0)
    }

    @Test
    func emptyReferenceWithEmptyHypothesisIsZero() {
        #expect(WER.compute(hypothesis: "", reference: "") == 0)
    }

    @Test
    func emptyReferenceWithWordsReportsInfinity() {
        #expect(WER.compute(hypothesis: "hello", reference: "") == .infinity)
    }

    @Test
    func tokenizerStripsUnicodePunctuation() {
        let tokens = WER.tokens(from: "Hello — world; it's fine.")
        #expect(tokens == ["hello", "world", "it", "s", "fine"])
    }
}
