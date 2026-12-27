// Opt-in ASR-quality tests (SPEC §16).
//
// For each `<name>.wav` + `<name>.ref.txt` pair in the corpus
// directory, transcribe via `JystTranscription.Transcriber` and
// assert WER against the baseline threshold declared in
// `Tests/JystAsrQualityTests/baselines.json` (or a project-wide
// default when a sample has no row).
//
// Gated behind the `JYST_ASR_TESTS` env var because the tests need
// the ~630 MB Parakeet model loaded locally (SpeechModel.isDownloaded
// must be true) and a corpus that is deliberately git-ignored. See
// README §Testing for the opt-in flow.
//
// Regular `import JystTranscription` — not `@testable` — so the
// FluidAudio Rust-trait symbols stay out of the test executable
// reachability set (Package.swift has the matching comment).

import Foundation
import JystCore
import JystTranscription
import Testing

@Suite(
    "ASR quality (opt-in)",
    .enabled(if: ProcessInfo.processInfo.environment["JYST_ASR_TESTS"] == "1"))
struct AsrQualityTests {
    @Test
    func corpusMeetsBaseline() async throws {
        let dir = try CorpusLocator.corpusDirectory()
        let samples = try CorpusLocator.samples(in: dir)
        guard !samples.isEmpty else {
            Issue.record("no corpus samples found under \(dir.path)")
            return
        }

        guard SpeechModel.isDownloaded() else {
            let message =
                "Parakeet model not downloaded; run the app once and click Download, "
                + "or set JYST_MODEL_DIR to a pre-populated cache."
            Issue.record(Comment(rawValue: message))
            return
        }

        let baselines = (try? BaselineFile.load()) ?? BaselineFile.empty
        let transcriber = Transcriber(model: SpeechModel())
        var failed: [String] = []

        for sample in samples {
            let reference = try String(contentsOf: sample.referenceURL, encoding: .utf8)
            let transcript = try await transcriber.transcribeFile(sample.audioURL)
            let hypothesis = transcript.segments
                .map { $0.text }
                .joined(separator: " ")
            let wer = WER.compute(hypothesis: hypothesis, reference: reference)
            let threshold = baselines.threshold(for: sample.name)
            let verdict = wer <= threshold ? "PASS" : "FAIL"
            print(
                String(
                    format: "  %@  WER=%.3f  baseline=%.3f  (%@)",
                    verdict, wer, threshold, sample.name))
            if wer > threshold {
                failed.append(
                    String(
                        format: "%@: WER=%.3f > baseline=%.3f",
                        sample.name, wer, threshold))
            }
        }

        #expect(failed.isEmpty, "WER regressions:\n\(failed.joined(separator: "\n"))")
    }
}

// MARK: - Corpus discovery

enum CorpusLocator {
    enum Error: Swift.Error, CustomStringConvertible {
        case directoryMissing(URL)
        var description: String {
            switch self {
            case .directoryMissing(let url):
                return "corpus directory missing: \(url.path)"
            }
        }
    }

    struct Sample {
        let name: String  // file stem, e.g. "libri-1272-128104"
        let audioURL: URL  // <stem>.wav
        let referenceURL: URL  // <stem>.ref.txt
    }

    /// Resolves the corpus directory. Prefers `JYST_TESTDATA_DIR` if
    /// set, otherwise walks up from this source file to the project
    /// root and returns `<root>/.local/testdata/corpus`.
    static func corpusDirectory() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["JYST_TESTDATA_DIR"],
            !override.isEmpty
        {
            let url = URL(fileURLWithPath: override, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw Error.directoryMissing(url)
            }
            return url
        }
        let thisFile = URL(fileURLWithPath: #filePath)
        // <root>/Tests/JystAsrQualityTests/AsrQualityTests.swift
        let root =
            thisFile
            .deletingLastPathComponent()  // Tests/JystAsrQualityTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // <root>
        let corpus = root.appendingPathComponent(".local/testdata/corpus", isDirectory: true)
        guard FileManager.default.fileExists(atPath: corpus.path) else {
            throw Error.directoryMissing(corpus)
        }
        return corpus
    }

    /// Lists every `<stem>.wav` in `dir` that has a matching
    /// `<stem>.ref.txt` sibling. Orphan audio or orphan reference
    /// files are ignored — a missing pair is not an error so partial
    /// corpora still exercise the harness.
    static func samples(in dir: URL) throws -> [Sample] {
        let fm = FileManager.default
        let contents = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        var pairs: [Sample] = []
        for name in contents where name.hasSuffix(".wav") {
            let stem = String(name.dropLast(".wav".count))
            let audio = dir.appendingPathComponent(name)
            let ref = dir.appendingPathComponent("\(stem).ref.txt")
            guard fm.fileExists(atPath: ref.path) else { continue }
            pairs.append(Sample(name: stem, audioURL: audio, referenceURL: ref))
        }
        return pairs
    }
}

// MARK: - Baseline thresholds

struct BaselineFile: Decodable {
    static let defaultThreshold: Double = 0.20

    let `default`: Double?
    let samples: [String: Double]?

    static var empty: BaselineFile { BaselineFile(default: nil, samples: nil) }

    func threshold(for sampleName: String) -> Double {
        if let perSample = samples?[sampleName] { return perSample }
        return `default` ?? Self.defaultThreshold
    }

    /// Reads `Tests/JystAsrQualityTests/baselines.json`, resolved
    /// relative to this source file so the thresholds stay in the
    /// repo (the corpus itself is git-ignored and the per-sample
    /// numbers belong under version control, not next to downloaded
    /// audio). Returns `empty` when the file is missing — a fresh
    /// clone without the tracked file just gets the
    /// `defaultThreshold` for every sample.
    static func load() throws -> BaselineFile {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("baselines.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(BaselineFile.self, from: data)
    }
}
