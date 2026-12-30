import CoreAudio

/// The one clock the runner and every player process share.
enum HostClock {
    static func now() -> Double { seconds(AudioGetCurrentHostTime()) }

    static func seconds(_ hostTime: UInt64) -> Double {
        Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
    }
}
