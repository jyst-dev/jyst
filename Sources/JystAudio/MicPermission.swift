import AVFoundation
import Foundation

/// Microphone access state, abstracted over `AVCaptureDevice` so callers
/// do not have to model `restricted` separately — for Jyst's purposes it
/// behaves the same as `denied` (no access, user cannot change it from
/// inside the app).
public enum MicPermission: Sendable, Equatable {
    case notDetermined
    case denied
    case authorized

    public static func current() -> MicPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        case .authorized: return .authorized
        @unknown default: return .denied
        }
    }

    public static func request() async -> MicPermission {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        return granted ? .authorized : .denied
    }
}
