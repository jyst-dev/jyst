import AVFoundation
import Foundation

/// Loads a WAV (or any `AVAudioFile`-readable) container and returns
/// the Float32 sample array `AsrManager.transcribe(samples:)` expects:
/// 16 kHz, mono. Automatically resamples and down-mixes via
/// `AVAudioConverter` so fixtures do not have to be pre-conditioned.
///
/// The transcription pipeline (SPEC §6) normalizes to 16 kHz mono
/// before ASR regardless of lane. `WAVLoader` is the counterpart to
/// `PCMLoader` for files that carry a header: the production
/// recording path uses `PCMLoader` because `JystAudio.MicRecorder`
/// spools headerless Int16 LE, while the headless CLI and the
/// ASR-quality test harness accept WAV files from external sources
/// (LibriSpeech, `say` fixtures, user recordings).
public enum WAVLoader {
    public enum Error: Swift.Error, Equatable {
        case fileOpen(path: String, message: String)
        case converterInit(path: String)
        case convertFailed(path: String, message: String)
        case readFailed(path: String, message: String)
    }

    /// The format `JystTranscription.Transcriber` expects downstream.
    /// Centralized so the headless path and the production path use
    /// the exact same target format.
    public static let targetSampleRate: Double = 16_000
    public static let targetChannelCount: AVAudioChannelCount = 1

    public static func loadMono16kFloat32(from url: URL) throws -> [Float] {
        let input: AVAudioFile
        do {
            input = try AVAudioFile(forReading: url)
        } catch {
            throw Error.fileOpen(path: url.path, message: error.localizedDescription)
        }

        guard
            let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: targetChannelCount,
                interleaved: false)
        else {
            throw Error.converterInit(path: url.path)
        }

        // Fast path: file is already 16 kHz mono Float32. Read into a
        // single buffer and return without the converter.
        let processingFormat = input.processingFormat
        if processingFormat.sampleRate == targetSampleRate,
            processingFormat.channelCount == targetChannelCount,
            processingFormat.commonFormat == .pcmFormatFloat32
        {
            return try readAll(input, into: targetFormat)
        }

        guard let converter = AVAudioConverter(from: processingFormat, to: targetFormat) else {
            throw Error.converterInit(path: url.path)
        }

        return try convertAll(input: input, converter: converter, target: targetFormat)
    }

    private static func readAll(
        _ input: AVAudioFile, into format: AVAudioFormat
    ) throws -> [Float] {
        let frameCount = AVAudioFrameCount(input.length)
        guard frameCount > 0 else { return [] }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw Error.readFailed(path: input.url.path, message: "pcm buffer alloc failed")
        }
        do {
            try input.read(into: buffer)
        } catch {
            throw Error.readFailed(path: input.url.path, message: error.localizedDescription)
        }
        return floats(from: buffer)
    }

    private static func convertAll(
        input: AVAudioFile, converter: AVAudioConverter, target: AVAudioFormat
    ) throws -> [Float] {
        // Pull the whole source file in one go. For the file sizes
        // this harness deals with (< a few minutes of 16 kHz audio)
        // that is a handful of megabytes — cheaper than a streaming
        // loop, and `AVAudioConverter` is happy to be called once
        // with a large input buffer.
        let sourceFormat = input.processingFormat
        let sourceFrameCount = AVAudioFrameCount(input.length)
        guard sourceFrameCount > 0 else { return [] }

        guard
            let sourceBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat, frameCapacity: sourceFrameCount)
        else {
            throw Error.readFailed(path: input.url.path, message: "source buffer alloc failed")
        }
        do {
            try input.read(into: sourceBuffer)
        } catch {
            throw Error.readFailed(path: input.url.path, message: error.localizedDescription)
        }

        // Output buffer sized for one `convert(to:)` call's worth of
        // frames. `AVAudioConverter` writes up to this each call and
        // the drain loop below keeps pumping until the converter
        // reports `.endOfStream`, which guarantees the resampler's
        // filter-delay tail is flushed even on common 44.1/48 kHz
        // → 16 kHz down-samples where the one-shot path would drop
        // trailing samples.
        let chunkFrames: AVAudioFrameCount = 16_384
        guard let chunk = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunkFrames)
        else {
            throw Error.convertFailed(path: input.url.path, message: "target buffer alloc failed")
        }

        var consumed = false
        var collected: [Float] = []
        // Size the collector conservatively so it rarely reallocates.
        let ratio = target.sampleRate / sourceFormat.sampleRate
        collected.reserveCapacity(Int((Double(sourceFrameCount) * ratio).rounded(.up)) + 1024)

        while true {
            chunk.frameLength = 0
            var convertError: NSError?
            let status = converter.convert(to: chunk, error: &convertError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }

            collected.append(contentsOf: floats(from: chunk))

            switch status {
            case .haveData:
                continue
            case .inputRanDry:
                // Converter reports it needs more input; our block
                // already signaled `.endOfStream`, so this is just
                // the drain condition on some SDK versions. Stop.
                return collected
            case .endOfStream:
                return collected
            case .error:
                throw Error.convertFailed(
                    path: input.url.path,
                    message: convertError?.localizedDescription ?? "unknown")
            @unknown default:
                throw Error.convertFailed(
                    path: input.url.path, message: "unknown converter status")
            }
        }
    }

    private static func floats(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: frameCount))
    }
}
