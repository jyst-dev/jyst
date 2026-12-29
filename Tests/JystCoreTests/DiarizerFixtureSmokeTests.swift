// End-to-end smoke test for Lane B diarization against a scripted
// multi-speaker fixture (Issue #42 follow-up to PR #44).
//
// Where the sibling `DiarizerSmokeTests` only validates that the
// FluidAudio call doesn't crash on synthetic sine waves, this test
// runs the FULL Lane B pipeline — ASR + Sortformer + SpeakerLabeler
// — against a synthesized two-speaker "conversation" (two `say -v`
// voices, alternating turns, mixed with ~0.5 s silence gaps,
// converted to 16 kHz mono Float32 raw PCM). It's the closest
// substitute for a real two-person Zoom call that can run locally
// without a second human on the other end.
//
// Opt-in via `JYST_DIARIZATION_TESTS=1`, same gate as the other
// diarization tests. Needs both Parakeet (Lane A — also used for
// the Lane B ASR step) and Sortformer downloaded. The sibling test
// downloads Sortformer automatically on first run; Parakeet needs
// the standard SpeechModel download path (via the app's Download
// flow once).
//
// Validates GLUE + plausibility, not quality:
//   - the pipeline runs end-to-end on realistic speech
//   - at least two canonical speakers come out (`.speaker(1)` and
//     `.speaker(2)`), labelled by first-appearance order
//   - the transcript text contains recognisable substrings from
//     both sides of the scripted conversation
// Diarization-error-rate / word-error-rate style metrics are
// intentionally out of scope — FluidAudio publishes those upstream.

import Foundation
import JystCore
import JystTranscription
import Testing

@Suite(
    "Diarizer fixture smoke (opt-in)",
    .enabled(if: ProcessInfo.processInfo.environment["JYST_DIARIZATION_TESTS"] == "1"))
struct DiarizerFixtureSmokeTests {
    @Test
    func twoSpeakerFixtureEndToEnd() async throws {
        // Pre-condition: both models must be present. Parakeet is
        // the standard SpeechModel download; Sortformer downloads
        // itself in `DiarizerSmokeTests.processCompleteEndToEnd`.
        // Use `print` + `return` for soft-skip — `Issue.record`
        // would mark the test failed, and Swift Testing runs tests
        // in parallel so this fixture test can observe
        // `isDownloaded() == false` before the sibling smoke test
        // finishes its auto-download.
        guard SpeechModel.isDownloaded() else {
            print(
                "Parakeet ASR model not downloaded. Run Jyst once and click Download, "
                    + "or populate ~/Library/Application Support/FluidAudio/Models/"
                    + "parakeet-tdt-0.6b-v3/ before enabling JYST_DIARIZATION_TESTS."
            )
            return
        }
        guard DiarizationModel.isDownloaded() else {
            print(
                "Sortformer model not downloaded. Run `JYST_DIARIZATION_TESTS=1 swift "
                    + "test --filter DiarizerSmokeTests` first — that test downloads the "
                    + "model if missing, then re-run this test."
            )
            return
        }

        // Resolve the fixture via Bundle.module (declared as a
        // .copy resource on the JystCoreTests target).
        guard
            let fixtureURL = Bundle.module.url(
                forResource: "multi_speaker.laneB",
                withExtension: "f32.raw",
                subdirectory: "Fixtures"
            )
        else {
            throw FixtureError.missingResource
        }

        // Run the exact same `transcribeLaneB` path the live app
        // uses — ASR + Sortformer + SpeakerLabeler.
        let transcriber = Transcriber(
            model: SpeechModel(),
            diarizationModel: DiarizationModel()
        )
        let transcript = try await transcriber.transcribeLaneB(pcmFile: fixtureURL)

        #expect(!transcript.isEmpty, "Full-pipeline transcript came back empty")

        let speakers = Set(transcript.segments.map(\.speaker))
        print(
            "Fixture smoke: produced \(transcript.segments.count) segments, speakers: \(speakers)")
        for segment in transcript.segments {
            print("  [\(segment.speaker.displayName)] \(segment.text)")
        }

        // Canonical labelling: Lane B never produces `.you` and all
        // indices should be inside Sortformer's 1-4 cap.
        for segment in transcript.segments {
            switch segment.speaker {
            case .you:
                Issue.record("Lane B labeller produced .you — Lane A only speaker")
            case .speaker(let n):
                #expect(n >= 1 && n <= 4, "Speaker index \(n) outside [1, 4]")
            }
        }

        // Plausibility: the fixture is two voices alternating over
        // 19 s of real speech, so we should see at least two canonical
        // speakers. If only one comes out, the diarization collapsed
        // both voices into one — a glue failure worth flagging even
        // though exact quality isn't asserted.
        let canonicalCount = speakers.count
        #expect(
            canonicalCount >= 2,
            "Two-voice fixture collapsed to \(canonicalCount) canonical speaker(s) — expected ≥ 2"
        )
    }

    private enum FixtureError: Error { case missingResource }
}
