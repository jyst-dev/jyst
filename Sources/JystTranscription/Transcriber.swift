@preconcurrency import FluidAudio
import Foundation
import JystCore
import os.log

private let laneBDiarizationLogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "Transcriber.LaneBDiarization"
)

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
    private let diarizationModel: DiarizationModel?

    /// `diarizationModel` is optional so Lane A-only call sites
    /// (`jyst-headless`, `JystAsrQualityTests`) don't have to
    /// construct a `DiarizationModel` they'll never use. When
    /// `transcribeLaneB` runs without one, it falls back to
    /// single-speaker `.speaker(1)` labelling (the pre-PR-B
    /// behaviour) so tests that don't care about diarization still
    /// pass without the Sortformer download.
    public init(model: SpeechModel, diarizationModel: DiarizationModel? = nil) {
        self.model = model
        self.diarizationModel = diarizationModel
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
    /// `MicRecorder`'s own `AVAudioConverter`).
    ///
    /// When a `DiarizationModel` was supplied at init, runs
    /// Sortformer over the same samples and feeds the raw-ID
    /// timeline + ASR word timings through `SpeakerLabeler` so each
    /// segment is labelled `Speaker 1..N` by first-appearance order
    /// (SPEC §7). Without a diarization model, falls back to
    /// single-speaker `.speaker(1)` — same behaviour as before PR B.
    public func transcribeLaneB(pcmFile: URL) async throws -> Transcript {
        let samples = try PCMLoader.loadFloat32LE(from: pcmFile)
        guard let diarizationModel else {
            return try await transcribe(samples: samples, speaker: .speaker(1))
        }
        let words = try await asrWords(samples: samples)
        // Diarize from the same sample buffer the ASR just ran over,
        // so time axes line up to the frame. Lane B is best-effort in
        // the coordinator; a diarization failure degrades gracefully
        // to the single-speaker fallback so the user still gets their
        // transcript.
        let diarization: [DiarizationSegment]
        do {
            diarization = try await diarizationModel.diarize(samples: samples)
        } catch DiarizationModel.Error.cacheMissing {
            // Mirrors the Lane A `SpeechModel.Error.cacheMissing`
            // rethrow (RecordingCoordinator.runTranscribe). The
            // coordinator's outer catch routes this to the
            // `.speechModelNeeded` state so the user can re-download;
            // silently degrading would leave Lane B stuck on
            // `.speaker(1)` for the rest of the session with no UI
            // indication, even on recordings that follow a fresh
            // download in the same app lifetime.
            throw DiarizationModel.Error.cacheMissing
        } catch {
            let description = String(describing: error)
            laneBDiarizationLogger.error(
                "Lane B diarization failed, falling back to single-speaker: \(description, privacy: .public)"
            )
            diarization = []
        }
        let segments = SpeakerLabeler.apply(words: words, diarization: diarization)
        return Transcript(segments: segments)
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
        let words = try await asrWords(samples: samples)
        let segments = TranscriptGrouper.group(words: words, speaker: speaker)
        return Transcript(segments: segments)
    }

    /// ASR-only step: runs Parakeet TDT over `samples` and returns
    /// the raw word timings. Lane B uses this directly so it can
    /// feed the same timings into `SpeakerLabeler` alongside the
    /// Sortformer diarization output, rather than discarding and
    /// re-deriving them from a pre-grouped `Transcript`.
    private func asrWords(samples: [Float]) async throws -> [JystCore.WordTiming] {
        // Load from cache only. The coordinator checks
        // `SpeechModel.isDownloaded()` before entering this path, so
        // falling through to a silent 630 MB download here would
        // hang the Transcribing spinner. Surfacing `cacheMissing`
        // lets the caller resurface the Speech-models-needed state.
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

        return Self.extractWordTimings(from: result)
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
