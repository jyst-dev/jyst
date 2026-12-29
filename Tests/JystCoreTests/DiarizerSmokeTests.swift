// PR B smoke test for Lane B diarization (Issue #42).
//
// This test is OPT-IN behind `JYST_DIARIZATION_TESTS=1` because it
// needs the ~100 MB offline Sortformer v2.1 model loaded locally
// (`DiarizationModel.isDownloaded() == true`). It does NOT validate
// diarization *quality* — FluidAudio already does that against AMI
// (17.7 % DER published upstream) and ships a
// `diarization-benchmark --auto-download` CLI for anyone who wants
// to tune. What it validates is our *glue*:
//
//   - the FluidAudio API is wired to our model-cache path
//   - `OfflineSortformerDiarizer.processComplete` runs end-to-end
//     over a synthesized multi-tone buffer without crashing
//   - the output is mapped into `[JystCore.DiarizationSegment]` with
//     chronological ordering
//   - `SpeakerLabeler.apply(words:, diarization:)` produces labelled
//     `TranscriptSegment`s with `Speaker 1..N` by first-appearance
//     order and the Sortformer `numSpeakers = 4` cap
//
// Audio content is pure sine waves — no speech. The ASR path isn't
// exercised here (nothing to transcribe), so we construct the word
// timings by hand and only exercise the diarization + labeler glue.

import Foundation
import JystCore
import JystTranscription
import Testing

@Suite(
    "Diarizer smoke (opt-in)",
    .enabled(if: ProcessInfo.processInfo.environment["JYST_DIARIZATION_TESTS"] == "1"))
struct DiarizerSmokeTests {
    @Test
    func processCompleteEndToEnd() async throws {
        guard DiarizationModel.isDownloaded() else {
            Issue.record(
                Comment(
                    rawValue:
                        "Sortformer model not downloaded; run the app once and click Download, "
                        + "or pre-populate ~/Library/Application Support/FluidAudio/Models/"
                        + "diar-streaming-sortformer-coreml/."
                )
            )
            return
        }

        let samples = Self.makeSyntheticMultiSpeakerSamples()
        let diarization = try await DiarizationModel().diarize(samples: samples)

        // Sortformer is a *speech* diarizer and we feed it pure sine
        // waves, so an empty finalized timeline is a plausible
        // upstream result (not a Jyst-glue regression). Record a
        // warning and skip — the glue we need to validate (end-to-end
        // call, model-cache path, mapping into `DiarizationSegment`)
        // has already succeeded by this point.
        guard !diarization.isEmpty else {
            Issue.record(
                Comment(
                    rawValue:
                        "Sortformer returned zero finalized segments for the sine-wave buffer. "
                        + "Not a Jyst-glue regression — upstream behaviour on non-speech audio."
                )
            )
            return
        }

        // Sortformer's numSpeakers cap is 4, so the output can't
        // exceed that.
        let speakerIDs = Set(diarization.map(\.rawSpeakerID))
        #expect(speakerIDs.count <= 4, "Sortformer returned >4 speakers (model cap is 4)")

        // Segments are chronological (DiarizationModel.diarize sorts
        // them before returning so SpeakerLabeler sees a stable order).
        let starts = diarization.map(\.startSeconds)
        #expect(starts == starts.sorted())

        // Glue test: hand-roll word timings that line up with the
        // synthesized voice regions, run SpeakerLabeler, assert the
        // output is valid Speaker 1..N.
        let words = Self.wordTimingsMatchingSyntheticRegions()
        let labelled = SpeakerLabeler.apply(words: words, diarization: diarization)

        #expect(!labelled.isEmpty)
        for segment in labelled {
            switch segment.speaker {
            case .you:
                Issue.record("Lane B labeller produced .you — Lane A only speaker")
            case .speaker(let n):
                #expect(
                    n >= 1 && n <= 4,
                    "Speaker index \(n) outside [1, 4] — first-appearance renaming or cap broke"
                )
            }
        }
    }

    // MARK: - Fixture

    /// Synthesized ~10 s multi-tone buffer at 16 kHz mono (Float32).
    /// Three distinct frequencies (220 Hz, 330 Hz, 440 Hz) stand in
    /// for three "voices", separated by silence gaps. Same recipe
    /// FluidAudio uses in its own `DiarizationTestFixtures`.
    private static func makeSyntheticMultiSpeakerSamples() -> [Float] {
        let sampleRate: Double = 16_000
        let segments: [(duration: Double, frequency: Double)] = [
            (2.0, 220),
            (0.5, 0),  // silence
            (2.0, 330),
            (0.5, 0),
            (2.0, 440),
            (0.5, 0),
            (1.5, 220),
            (0.5, 0),
            (1.5, 330),
        ]
        var samples: [Float] = []
        for (duration, frequency) in segments {
            let frameCount = Int(duration * sampleRate)
            if frequency == 0 {
                samples.append(contentsOf: repeatElement(0, count: frameCount))
                continue
            }
            for frame in 0..<frameCount {
                let t = Double(frame) / sampleRate
                let envelope = Float(min(1.0, t * 12.0)) * Float(min(1.0, (duration - t) * 12.0))
                let amplitude: Float = 0.3
                samples.append(Float(sin(2.0 * .pi * frequency * t)) * amplitude * envelope)
            }
        }
        return samples
    }

    /// One word per voice region, placed at the midpoint of each
    /// synthesized tone block. Lets SpeakerLabeler produce a
    /// labelled transcript without going through ASR.
    private static func wordTimingsMatchingSyntheticRegions() -> [WordTiming] {
        // Matching start offsets to `makeSyntheticMultiSpeakerSamples`.
        let regions: [(start: Double, end: Double, text: String)] = [
            (0.5, 1.5, "one"),
            (3.0, 4.0, "two"),
            (5.5, 6.5, "three"),
            (8.0, 8.5, "four"),
            (10.0, 10.5, "five"),
        ]
        return regions.map {
            WordTiming(text: $0.text, startSeconds: $0.start, endSeconds: $0.end)
        }
    }
}
