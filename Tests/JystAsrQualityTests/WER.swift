// Word Error Rate (WER) helper for the ASR-quality harness
// (SPEC §16). Pure Swift; lives in the test target because WER is a
// quality-gate concept, not production code.
//
// Definition (standard, per Woodland et al. and every ASR benchmark):
//   WER = (S + D + I) / N
// where S, D, I are substitution / deletion / insertion edits between
// a token stream and the reference, and N is the reference token
// count. Implementation is the usual Wagner-Fischer dynamic program.
//
// Normalization: lowercase the whole string, strip punctuation, and
// collapse whitespace. This matches what LibriSpeech and most ASR
// benchmarks do by default — not tuned for Jyst beyond the obvious.

import Foundation

enum WER {
    /// Computes WER of `hypothesis` against `reference`. Returns
    /// `.infinity` when the reference is empty (not a meaningful
    /// metric, but survivable — callers should special-case).
    static func compute(hypothesis: String, reference: String) -> Double {
        let hyp = tokens(from: hypothesis)
        let ref = tokens(from: reference)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : .infinity }
        let distance = levenshtein(hyp, ref)
        return Double(distance) / Double(ref.count)
    }

    /// Lowercase, strip punctuation, split on whitespace.
    static func tokens(from text: String) -> [String] {
        let lowered = text.lowercased()
        let stripped = lowered.unicodeScalars.map { scalar -> Character in
            // Keep letters, digits, and whitespace; everything else
            // (periods, commas, apostrophes, punctuation of any
            // Unicode category) becomes a space to be collapsed.
            if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                || CharacterSet.whitespaces.contains(scalar)
                || scalar == "\n"
            {
                return Character(scalar)
            }
            return " "
        }
        return String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
    }

    /// Classic O(|a|·|b|) edit-distance DP. Returns the minimum
    /// number of substitutions/deletions/insertions to turn `a` into
    /// `b`. Sufficient for the corpus sizes the harness targets
    /// (< a few minutes of audio per clip).
    private static func levenshtein(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = Swift.min(
                    current[j - 1] + 1,  // insertion
                    previous[j] + 1,  // deletion
                    previous[j - 1] + cost  // substitution
                )
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
