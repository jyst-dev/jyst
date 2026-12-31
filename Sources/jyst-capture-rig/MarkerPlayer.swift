import AudioToolbox
import CaptureRigCore
import CoreAudio
import Foundation
import os

/// `play` mode: one audio process that plays markers on request.
///
/// Copied into the fake call app it stands in for a call app's audio helper;
/// run from outside that bundle it stands in for the person at the Mac. The
/// output stays open between markers, as a call app's does.
///
/// Reads `<marker> <host seconds>` lines from stdin, and `open` when it was told
/// to open its output later. Exits when stdin closes, so a player cannot
/// outlive the runner.
final class MarkerPlayer: Sendable {
    private struct Cue: Sendable {
        let samples: [Float]
        let at: Double
    }

    private static let sampleRate = 48_000.0

    private let cues = OSAllocatedUnfairLock(initialState: [Cue]())

    /// Plays at `level` (0...1). Follows the default output, or stays on
    /// `deviceUID` when given. With `opensLater` it has an audio output from
    /// the start, but plays nothing on it until told to.
    static func run(level: Float, deviceUID: String?, opensLater: Bool = false) throws -> Never {
        let player = MarkerPlayer()
        let unit = try player.makeOutput(deviceUID: deviceUID)
        if !opensLater { try check(AudioOutputUnitStart(unit), "start the output unit") }
        print("ready")
        fflush(stdout)
        while let line = readLine() {
            if line == "open" {
                try check(AudioOutputUnitStart(unit), "start the output unit")
                continue
            }
            let fields = line.split(separator: " ")
            guard fields.count == 2, let id = Int(fields[0]), let at = Double(fields[1]) else {
                continue
            }
            let samples = Marker(id: id).samples(sampleRate: sampleRate).map { $0 * level }
            player.cues.withLock { $0.append(Cue(samples: samples, at: at)) }
        }
        exit(0)
    }

    private func makeOutput(deviceUID: String?) throws -> AudioUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: deviceUID == nil
                ? kAudioUnitSubType_DefaultOutput : kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw RigError("no output audio unit")
        }
        var instance: AudioUnit?
        try check(AudioComponentInstanceNew(component, &instance), "create the output unit")
        guard let unit = instance else { throw RigError("no output audio unit") }

        if let deviceUID {
            var device = try AudioDevices.id(forUID: deviceUID)
            try check(
                AudioUnitSetProperty(
                    unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                    &device, UInt32(MemoryLayout<AudioDeviceID>.size)),
                "pin the output device")
        }

        var format = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        try check(
            AudioUnitSetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)),
            "set the playback format")

        // Retained for the life of the process, which `run` never returns from.
        var callback = AURenderCallbackStruct(
            inputProc: { context, _, timestamp, _, frames, buffers in
                guard let buffers else { return noErr }
                Unmanaged<MarkerPlayer>.fromOpaque(context).takeUnretainedValue()
                    .render(at: timestamp.pointee, frames: Int(frames), into: buffers)
                return noErr
            },
            inputProcRefCon: Unmanaged.passRetained(self).toOpaque())
        try check(
            AudioUnitSetProperty(
                unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
            "set the render callback")
        try check(AudioUnitInitialize(unit), "initialize the output unit")
        return unit
    }

    /// Places each cue by host time rather than by counting frames, so markers
    /// stay on time across an output device change.
    private func render(
        at timestamp: AudioTimeStamp, frames: Int,
        into buffers: UnsafeMutablePointer<AudioBufferList>
    ) {
        let bufferStart = HostClock.seconds(timestamp.mHostTime)
        let current = cues.withLock { $0 }
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            data.update(repeating: 0, count: frames)
            for cue in current {
                let offset = Int(((bufferStart - cue.at) * Self.sampleRate).rounded())
                let first = max(0, -offset)
                let last = min(frames, cue.samples.count - offset)
                guard first < last else { continue }
                for frame in first..<last { data[frame] += cue.samples[offset + frame] }
            }
        }
    }
}
