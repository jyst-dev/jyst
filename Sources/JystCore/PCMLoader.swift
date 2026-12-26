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
