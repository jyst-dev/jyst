/// Works out how much silence a lane's file is missing, so that a sample's
/// position in the file always says when it was recorded (SPEC §6.1).
///
/// Times are seconds on the host clock. The caller says how much is in the
/// file, so audio that failed to be written counts as missing too.
struct LaneTimeline {
    /// Shortfalls below this are left alone. An ordinary recording has some:
    /// the resampler holds back a few samples, and a microphone's clock runs
    /// slightly off the Mac's. Filling those would put clicks into speech.
    /// They are not forgotten: once they add up to this much, they are filled.
    static let tolerance = 0.05

    /// The longest the first block can plausibly have waited before it got
    /// here. `AudioTap` holds at most 2 s of audio.
    static let maxFirstBlockDelay = 3.0

    let sampleRate: Int
    /// When the recording began. A microphone can take seconds to send its
    /// first audio, and that wait is missing time like any other.
    let recordingStart: Double
    /// The time the file's first sample stands for.
    private var start: Double?

    init(sampleRate: Int, recordingStart: Double) {
        self.sampleRate = sampleRate
        self.recordingStart = recordingStart
    }

    /// Silent frames to write before a block of `frames` whose first frame was
    /// recorded at `recordedAt` and which arrived at `arrivedAt`.
    ///
    /// A block cannot have started later than its own length before it
    /// arrived, so a timestamp from the future never adds more silence than
    /// the time that really passed.
    mutating func missingFrames(
        before recordedAt: Double, frames: Int, arrivedAt: Double, framesInFile: Int
    ) -> Int {
        let latest = arrivedAt - Double(frames) / Double(sampleRate)
        var recorded = min(recordedAt, latest)
        if start == nil { recorded = max(recorded, latest - Self.maxFirstBlockDelay) }
        // The first block usually began just before the recording did.
        let start = self.start ?? min(recorded, recordingStart)
        self.start = start
        let missing = (recorded - start) * Double(sampleRate) - Double(framesInFile)
        guard missing >= Self.tolerance * Double(sampleRate) else { return 0 }
        return Int(missing.rounded())
    }
}
