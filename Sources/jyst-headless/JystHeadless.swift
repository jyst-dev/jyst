// jyst-headless — the ASR-quality test harness's CLI driver.
//
// Reads a WAV (or anything `AVAudioFile` can decode), runs it through
// the exact same `JystTranscription.Transcriber` the real app uses,
// and writes either a plain transcript (default — easier for WER
// comparison) or the full SPEC §9 Markdown note.
//
// Not shipped with the app bundle: this target exists to give the
// ASR-quality tests (SPEC §16) a stable entry point and to let the
// author scripts transcriptions outside the menu-bar flow.

import Foundation
import JystCore
import JystTranscription

@main
struct JystHeadless {
    static func main() async {
        let args = CommandLine.arguments
        switch parse(args: args) {
        case .help:
            printUsage(to: .standardOutput)
            exit(0)
        case .error:
            printUsage(to: .standardError)
            exit(2)
        case .ok(let parsed):
            await run(parsed)
        }
    }

    static func run(_ parsed: Parsed) async {
        let model = SpeechModel()
        guard SpeechModel.isDownloaded() else {
            FileHandle.standardError.write(
                Data(
                    ("jyst-headless: speech model is not downloaded. "
                        + "Run the app once and use Getting Started → Download, "
                        + "or set JYST_MODEL_DIR to a pre-downloaded cache.\n").utf8))
            exit(3)
        }
        let transcriber = Transcriber(model: model)

        do {
            let transcript = try await transcriber.transcribeFile(parsed.input)
            let body = parsed.format == .plain ? plainText(from: transcript) : markdown(transcript)
            try Data(body.utf8).write(to: parsed.output)
        } catch {
            FileHandle.standardError.write(
                Data("jyst-headless: \(error)\n".utf8))
            exit(1)
        }
    }

    // MARK: - CLI parse

    enum OutputFormat: String { case plain, markdown }

    struct Parsed {
        var input: URL
        var output: URL
        var format: OutputFormat
    }

    enum ParseResult {
        case ok(Parsed)
        case help
        case error
    }

    static func parse(args: [String]) -> ParseResult {
        var input: URL?
        var output: URL?
        var format: OutputFormat = .plain

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--input":
                guard i + 1 < args.count else { return .error }
                input = URL(fileURLWithPath: args[i + 1])
                i += 2
            case "--out":
                guard i + 1 < args.count else { return .error }
                output = URL(fileURLWithPath: args[i + 1])
                i += 2
            case "--format":
                guard i + 1 < args.count,
                    let parsed = OutputFormat(rawValue: args[i + 1])
                else { return .error }
                format = parsed
                i += 2
            case "--help", "-h":
                return .help
            default:
                return .error
            }
        }
        guard let input, let output else { return .error }
        return .ok(Parsed(input: input, output: output, format: format))
    }

    static func printUsage(to stream: FileHandle) {
        let usage = """
            jyst-headless — transcribe an audio file without the menu bar.

            Usage:
              jyst-headless --input <file.wav> --out <out.txt> [--format plain|markdown]

            --input    Input audio file. WAV or anything AVAudioFile reads.
                       Resampled to 16 kHz mono automatically.
            --out      Output path. Default format is plain text, one line
                       per transcript segment, suitable for WER comparison.
            --format   "plain" (default) or "markdown" for a SPEC §9 note.

            Exit codes: 0 success, 1 transcription error,
                        2 usage error, 3 speech model not downloaded.
            """
        stream.write(Data((usage + "\n").utf8))
    }

    // MARK: - Rendering

    static func plainText(from transcript: Transcript) -> String {
        transcript.segments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Minimal SPEC §9 Markdown render. Full `MarkdownTemplate` needs
    /// a `Context` with meeting metadata we do not have here; the
    /// harness's job is quality, not note ergonomics.
    static func markdown(_ transcript: Transcript) -> String {
        var lines: [String] = []
        for segment in transcript.segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            lines.append(
                "[\(formatTimestamp(segment.startSeconds))] \(label(segment.speaker)): \(body)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func label(_ speaker: TranscriptSegment.Speaker) -> String {
        switch speaker {
        case .you: return "You"
        case .speaker(let n): return "Speaker \(n)"
        }
    }

    static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}
