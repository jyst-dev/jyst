@preconcurrency import FluidAudio
import Foundation

/// Owns the Parakeet TDT v3 model lifecycle: on-disk cache check,
/// download on explicit user action, and lazy load into an
/// `AsrManager`.
///
/// FluidAudio caches models under its own path
/// (`~/Library/Application Support/FluidAudio/Models/<repo>`), which
/// deviates from SPEC §9.1 that specifies
/// `~/Library/Application Support/dev.jyst.Jyst/models/`. The
/// deviation is tracked as a known gap — using FluidAudio's
/// default path keeps this PR off its download-manager internals.
/// A follow-up PR can move the cache with `AsrModels.load(from:)`
/// if we decide the SPEC path matters more than simpler wiring.
public actor SpeechModel {
    public enum Error: Swift.Error, Equatable {
        case cacheMissing
        case downloadFailed(String)
        case loadFailed(String)
    }

    /// Approximate on-disk size of the Parakeet TDT v3 bundle, in
    /// bytes. Used by the Speech model needed popover state to show
    /// the "`<size>`" the user is committing to (SPEC §10.5). The
    /// exact size can replace this once FluidAudio exposes it.
    public static let approximateDownloadBytes: Int64 = 630 * 1_000_000

    private var manager: AsrManager?

    public init() {}

    /// Returns `true` when the Parakeet model files are already
    /// present in FluidAudio's cache — a fast on-disk check, no
    /// network, no load.
    public static func isDownloaded() -> Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory())
    }

    /// Whether the model is loaded into this instance. Does not
    /// touch the filesystem; call `prepare(...)` to load (or
    /// download-and-load) if necessary.
    public var isLoaded: Bool { manager != nil }

    public enum CacheMissReason: Equatable, Sendable {
        case notDownloaded
    }

    /// Loads the model from the on-disk cache. Throws
    /// `Error.cacheMissing` when the cache is empty or incomplete —
    /// the caller should surface the "Speech model needed" state
    /// and ask the user to Download, which is a separate call path.
    /// Never touches the network.
    public func loadCached() async throws -> AsrManager {
        if let manager { return manager }
        guard AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory()) else {
            throw Error.cacheMissing
        }
        let models: AsrModels
        do {
            models = try await AsrModels.load(from: AsrModels.defaultCacheDirectory())
        } catch {
            throw Error.loadFailed(String(describing: error))
        }
        return try await attach(models)
    }

    /// Downloads the model if the cache is empty, then loads it.
    /// Idempotent — repeated calls after a successful load return
    /// quickly. `onProgress`, if supplied, is called from an
    /// unspecified queue with fractions in `[0, 1]`.
    public func downloadAndLoad(
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AsrManager {
        if let manager { return manager }

        let models: AsrModels
        do {
            if let onProgress {
                let handler: ProgressHandler = { progress in
                    onProgress(progress.fractionCompleted)
                }
                models = try await AsrModels.downloadAndLoad(progressHandler: handler)
            } else {
                models = try await AsrModels.downloadAndLoad()
            }
        } catch {
            throw Error.downloadFailed(String(describing: error))
        }
        return try await attach(models)
    }

    private func attach(_ models: AsrModels) async throws -> AsrManager {
        let created = AsrManager(config: .default)
        do {
            try await created.loadModels(models)
        } catch {
            throw Error.loadFailed(String(describing: error))
        }
        manager = created
        return created
    }
}
