import AVFoundation
import Foundation
import MasterChainFoundation

/// The audio device's inputs reach MasterChain only with the microphone permission (macOS
/// delivers silence without it). Asked for when a route first plays an input.
package enum InputAccess {
    package static var isGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    package static var isDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    /// Asks once (macOS shows its dialog); `done` runs on the main thread with the answer.
    package static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            onMainSoon { done(granted) }
        }
    }
}
