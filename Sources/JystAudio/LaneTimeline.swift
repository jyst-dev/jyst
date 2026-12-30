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
    /// When the first sample in the file was recorded.
    private var start: Double?

    init(sampleRate: Int) {
        self.sampleRate = sampleRate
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
        let recorded = min(recordedAt, latest)
        guard let start else {
            let first = max(recorded, latest - Self.maxFirstBlockDelay)
            start = first - Double(framesInFile) / Double(sampleRate)
            return 0
        }
        let missing = (recorded - start) * Double(sampleRate) - Double(framesInFile)
        guard missing >= Self.tolerance * Double(sampleRate) else { return 0 }
        return Int(missing.rounded())
    }
}
