@preconcurrency import FluidAudio
import Foundation
import JystCore

/// Owns the offline Sortformer v2.1 model lifecycle for Lane B
/// diarization (SPEC §7): on-disk cache check, download on explicit
/// user action, lazy load, and the `diarize(samples:)` entry point
/// itself. All Sortformer work happens inside this actor so the
/// non-`Sendable` `OfflineSortformerDiarizer` never leaves its
/// isolation domain — callers always receive a plain-value
/// `[JystCore.DiarizationSegment]`, which is `Sendable`.
///
/// Parallel to `SpeechModel` in shape (`isDownloaded()` /
/// `downloadAndLoad(onProgress:)`). The two models are downloaded
/// together by `RecordingCoordinator`'s download flow so SPEC §10.7's
/// "Speech models needed" state covers both halves of the
/// transcription pipeline in one gesture.
///
/// FluidAudio caches models under
/// `~/Library/Application Support/FluidAudio/Models/<repo>/<bundle>`,
/// which deviates from SPEC §9.1's
/// `~/Library/Application Support/dev.jyst.Jyst/models/`. Same
/// deviation as `SpeechModel` — tracked as a known gap and deferred
/// until we decide the SPEC path matters more than simple wiring.
public actor DiarizationModel {
    public enum Error: Swift.Error, Equatable {
        case cacheMissing
        case downloadFailed(String)
        case loadFailed(String)
        case diarizationFailed(String)
    }

    /// Approximate on-disk size of the offline Sortformer v2.1 fp16
    /// bundle, in bytes. Used alongside `SpeechModel.approximateDownloadBytes`
    /// to render the combined download size in the "Speech models
    /// needed" popover copy (SPEC §10.7). FluidAudio doesn't expose
    /// an exact size; the figure here is drawn from the HF model
    /// card for `FluidInference/diar-streaming-sortformer-coreml`
    /// (fp16 bundle ~180-200 MB). Rounded up so the mid-download
    /// MB readout does not overrun the stated total. Refine with
    /// the real on-disk size once we observe one downloaded bundle.
    public static let approximateDownloadBytes: Int64 = 200 * 1_000_000

    /// FluidAudio's cache root — same path layout `SpeechModel` uses
    /// via `AsrModels.defaultCacheDirectory()`. We resolve it
    /// manually because `OfflineSortformerModels` has no equivalent
    /// public helper.
    private static func cacheRoot() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio/Models")
    }

    /// Fully-qualified on-disk path for the offline Sortformer v2.1
    /// fp16 bundle. Derived from FluidAudio's `Repo.sortformer`
    /// folder name (public enum, stable across patch releases) and
    /// `Sortformer.offlineBundle(precision:)`.
    private static func modelPath() -> URL {
        cacheRoot()
            .appendingPathComponent(Repo.sortformer.folderName)
            .appendingPathComponent(ModelNames.Sortformer.offlineBundle(precision: .fp16))
    }

    private var engine: OfflineSortformerDiarizer?

    public init() {}

    /// Returns `true` when the compiled `.mlmodelc` directory for the
    /// offline Sortformer v2.1 bundle exists on disk — a fast
    /// FileManager check, no network, no load.
    public static func isDownloaded() -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: modelPath().path, isDirectory: &isDir)
            && isDir.boolValue
    }

    /// Whether the engine is loaded into this instance. Does not
    /// touch the filesystem.
    public var isLoaded: Bool { engine != nil }

    /// Loads the Sortformer model from the on-disk cache. Throws
    /// `Error.cacheMissing` when the cache is empty — the caller
    /// should surface the "Speech models needed" state and ask the
    /// user to Download, which is a separate call path. Never
    /// touches the network.
    public func loadCached() async throws {
        if engine != nil { return }
        guard Self.isDownloaded() else {
            throw Error.cacheMissing
        }
        let instance = OfflineSortformerDiarizer()
        do {
            try await instance.initialize(modelPath: Self.modelPath())
        } catch {
            throw Error.loadFailed(String(describing: error))
        }
        engine = instance
    }

    /// Downloads the model if the cache is empty, then loads it.
    /// Idempotent — repeated calls after a successful load return
    /// quickly. `onProgress`, if supplied, is called from an
    /// unspecified queue with fractions in `[0, 1]`.
    public func downloadAndLoad(
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if engine != nil { return }

        let instance = OfflineSortformerDiarizer()
        do {
            if let onProgress {
                let handler: ProgressHandler = { progress in
                    onProgress(progress.fractionCompleted)
                }
                try await instance.initializeFromHuggingFace(progressHandler: handler)
            } else {
                try await instance.initializeFromHuggingFace()
            }
        } catch {
            throw Error.downloadFailed(String(describing: error))
        }
        engine = instance
    }

    /// Diarizes the given Lane B samples (16 kHz mono Float32) and
    /// returns `[JystCore.DiarizationSegment]` ready to feed into
    /// `SpeakerLabeler`. Runs `loadCached()` on first call; subsequent
    /// calls reuse the already-loaded engine. Empty input returns an
    /// empty result without touching the engine.
    ///
    /// Done on the model's own actor so `OfflineSortformerDiarizer`
    /// (non-`Sendable`) never leaves its isolation domain — the
    /// mapped `[DiarizationSegment]` is pure `Sendable` value types.
    public func diarize(samples: [Float]) async throws -> [DiarizationSegment] {
        guard !samples.isEmpty else { return [] }
        try await loadCached()
        guard let engine else {
            // Defensive — `loadCached()` either sets `engine` or throws.
            throw Error.loadFailed("engine not initialised after loadCached")
        }
        let timeline: DiarizerTimeline
        do {
            timeline = try engine.processComplete(samples)
        } catch {
            throw Error.diarizationFailed(String(describing: error))
        }
        // DiarizerTimeline stores segments per-speaker. Flatten into
        // a single chronological list — SpeakerLabeler sorts by first
        // appearance via the word timings, so it only needs a flat
        // segment list. Sorting by startSeconds here is defensive;
        // the labeler doesn't depend on it, but keeping the input
        // ordered reads better in logs.
        let flat: [DiarizationSegment] = timeline.speakers.values.flatMap { speaker in
            speaker.finalizedSegments.map {
                DiarizationSegment(
                    startSeconds: TimeInterval($0.startTime),
                    endSeconds: TimeInterval($0.endTime),
                    rawSpeakerID: $0.speakerIndex
                )
            }
        }
        return flat.sorted { $0.startSeconds < $1.startSeconds }
    }
}
