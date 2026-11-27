import AVFoundation
import Foundation

/// The audio device's inputs reach MasterChain only with the microphone permission (macOS
/// delivers silence without it). Asked for when a route first plays an input.
enum InputAccess {
    static var isGranted: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var isDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    /// Asks once (macOS shows its dialog); `done` runs on the main thread with the answer.
    static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }
}
