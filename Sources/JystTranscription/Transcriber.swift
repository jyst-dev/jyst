@preconcurrency import FluidAudio
import Foundation
import JystCore

/// The one entry point the app uses to turn a spooled PCM file into a
/// `Transcript`. Hides FluidAudio behind a small adapter so swapping
/// engines later (SPEC §7 "WhisperKit alternative deferred to v0.2.0")
/// is a localized change.
public actor Transcriber {
    public enum Error: Swift.Error, Equatable {
        case decoderInitFailed(String)
        case transcriptionFailed(String)
    }

    private let model: SpeechModel

    public init(model: SpeechModel) {
        self.model = model
    }

    /// Transcribes the Lane A PCM file at `pcmFile`. Returned segments
    /// are grouped from FluidAudio's per-token timings by pause
    /// length (see `TranscriptGrouper`). Every segment carries the
    /// `.you` speaker (SPEC §7 — Lane A is always You).
    public func transcribeLaneA(pcmFile: URL) async throws -> Transcript {
        let samples = try PCMLoader.loadInt16LE(from: pcmFile)
        return try await transcribe(samples: samples, speaker: .you)
    }

    /// Transcribes the Lane B PCM file at `pcmFile`. Reads 16 kHz
    /// mono **Float32 LE** — the format `JystAudio.SystemAudioRecorder`
    /// writes, because the vendored `AudioTapLib.AppAudioCapture`
    /// resampler emits Float32 (Lane A's Int16 LE comes from
    /// `MicRecorder`'s own `AVAudioConverter`). Labels every segment
    /// as `.speaker(1)` for now; `Speaker 1..N` diarization lands with
    /// the Sortformer wiring PR (SPEC §7).
    public func transcribeLaneB(pcmFile: URL) async throws -> Transcript {
        let samples = try PCMLoader.loadFloat32LE(from: pcmFile)
        return try await transcribe(samples: samples, speaker: .speaker(1))
    }

    /// Transcribes a headered audio file (WAV or anything
    /// `AVAudioFile` can read). Resamples and down-mixes to 16 kHz
    /// mono before handing samples to the ASR, so fixtures do not
    /// have to be pre-conditioned.
    ///
    /// Used by the `jyst-headless` executable and the opt-in
    /// ASR-quality test harness (SPEC §16). Not called by the live
    /// recording path — that uses `transcribeLaneA(pcmFile:)` on the
    /// headerless Int16 LE file `MicRecorder` spools.
    ///
    /// `speaker` defaults to `.you` because the harness's Lane A
    /// corpus is single-speaker. Diarized Lane B gets its own entry
    /// point once Sortformer wiring lands.
    public func transcribeFile(
        _ fileURL: URL, speaker: TranscriptSegment.Speaker = .you
    ) async throws -> Transcript {
        let samples = try WAVLoader.loadMono16kFloat32(from: fileURL)
        return try await transcribe(samples: samples, speaker: speaker)
    }

    /// Core ASR step shared by every public entry point. Takes
    /// 16 kHz-mono Float32 samples and returns a grouped `Transcript`.
    /// Model-cache loading is deferred here (not at `Transcriber` init)
    /// so the actor stays cheap to construct in test harnesses that
    /// never actually transcribe.
    private func transcribe(
        samples: [Float], speaker: TranscriptSegment.Speaker
    ) async throws -> Transcript {
        // Load from cache only. The coordinator checks
        // `SpeechModel.isDownloaded()` before entering this path, so
        // falling through to a silent 630 MB download here would
        // hang the Transcribing spinner. Surfacing `cacheMissing`
        // lets the caller resurface the Speech-model-needed state.
        let manager = try await model.loadCached()

        var state: TdtDecoderState
        do {
            state = try TdtDecoderState()
        } catch {
            throw Error.decoderInitFailed(String(describing: error))
        }

        let result: ASRResult
        do {
            result = try await manager.transcribe(samples, decoderState: &state)
        } catch {
            throw Error.transcriptionFailed(String(describing: error))
        }

        let words = Self.extractWordTimings(from: result)
        let segments = TranscriptGrouper.group(words: words, speaker: speaker)
        return Transcript(segments: segments)
    }

    /// Converts FluidAudio's per-token timings to our local
    /// `JystCore.WordTiming` sequence.
    ///
    /// Parakeet TDT emits SentencePiece sub-word tokens (one per ~90 ms
    /// slice), so streaming the raw `tokenTimings` into the Markdown
    /// transcript produces split-up pieces like `Про вер ка`.
    /// FluidAudio's own `buildWordTimings(from:)` reassembles them by
    /// word-boundary markers (`▁` / leading space), which is what we
    /// want. Falls back to a single word covering the whole duration
    /// when tokens aren't emitted, so the Markdown output still has one
    /// `[00:00:00] You:` line instead of nothing.
    ///
    /// Fully qualifying `JystCore.WordTiming` disambiguates from
    /// FluidAudio's own `WordTiming` type, which is also in scope.
    static func extractWordTimings(from result: ASRResult) -> [JystCore.WordTiming] {
        if let tokens = result.tokenTimings, !tokens.isEmpty {
            let fluidWords = buildWordTimings(from: tokens)
            if !fluidWords.isEmpty {
                return fluidWords.map {
                    JystCore.WordTiming(
                        text: $0.word,
                        startSeconds: $0.startTime,
                        endSeconds: $0.endTime
                    )
                }
            }
        }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return [
            JystCore.WordTiming(
                text: text,
                startSeconds: 0,
                endSeconds: result.duration
            )
        ]
    }
}
