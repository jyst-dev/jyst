// Vendored from pasrom/meeting-transcriber@f615fa3d (MIT, © 2025 pasrom).
@testable import AudioTapLib
import Foundation
import XCTest

final class MicCaptureErrorTests: XCTestCase {
    func testNoInputDeviceDescription() {
        let error = MicCaptureError.noInputDevice
        XCTAssertEqual(error.errorDescription, "No microphone hardware available")
    }
}
