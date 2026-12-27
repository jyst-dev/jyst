import Foundation

/// Loads the Int16 LE PCM files that `JystAudio.MicRecorder` spools
/// and converts them to the Float32 sample array FluidAudio expects.
///
/// The PCM files are headerless, so we cannot hand them to
/// AVAudioFile. We read raw bytes, divide by 32768.0, and let the
/// caller pass the `[Float]` to `AsrManager.transcribe(samples:)`.
public enum PCMLoader {
    public enum Error: Swift.Error, Equatable {
        case fileRead(path: String)
        case oddByteCount(path: String)
    }

    /// Reads `url` as 16 kHz mono Float32 LE and returns the samples
    /// as-is. Lane B (`SystemAudioRecorder`) writes this format
    /// directly because the vendored `AudioTapLib.AppAudioCapture`
    /// resampler emits Float32 — a conversion to Int16 LE in the
    /// RT-thread write path would force a copy per buffer with no
    /// benefit, so Lane B keeps the native format.
    public static func loadFloat32LE(from url: URL) throws -> [Float] {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw Error.fileRead(path: url.path)
        }
        guard data.count % MemoryLayout<Float>.size == 0 else {
            throw Error.oddByteCount(path: url.path)
        }
        let sampleCount = data.count / MemoryLayout<Float>.size
        guard sampleCount > 0 else { return [] }
        var floats = [Float](repeating: 0, count: sampleCount)
        // Bulk copy: on-disk layout is identical to the destination
        // and per-sample Swift loops are a measurable waste for the
        // ~115 MB files a long Lane B session produces. `copyBytes`
        // throws only on size mismatch (we sized exactly) or a nil
        // destination (we own the buffer), neither of which can
        // happen, so unwrap the result rather than ignore it.
        let copied = floats.withUnsafeMutableBytes { dst -> Int in
            data.copyBytes(to: dst)
        }
        guard copied == data.count else {
            throw Error.fileRead(path: url.path)
        }
        return floats
    }

    /// Reads `url` as 16 kHz mono Int16 LE and returns Float32 samples
    /// normalized to the `[-1, 1]` range.
    public static func loadInt16LE(from url: URL) throws -> [Float] {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw Error.fileRead(path: url.path)
        }
        guard data.count % 2 == 0 else {
            throw Error.oddByteCount(path: url.path)
        }
        let sampleCount = data.count / 2
        // Data.withUnsafeBytes on a zero-byte buffer returns a nil
        // baseAddress, so short-circuit before entering the closure.
        guard sampleCount > 0 else { return [] }
        var floats = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: Int16.self).baseAddress else { return }
            for i in 0..<sampleCount {
                let little = base[i]
                let host = Int16(littleEndian: little)
                floats[i] = Float(host) / 32_768.0
            }
        }
        return floats
    }
}
