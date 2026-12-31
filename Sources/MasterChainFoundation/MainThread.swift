import Foundation

/// Runs `body` on the main thread once the current work is done (a SwiftUI update, a layout
/// pass, an event, a callback from another thread) – for what must not happen inside it, like
/// resizing a window from inside a SwiftUI update.
package func onMainSoon(_ body: @escaping @MainActor () -> Void) {
    nonisolated(unsafe) let body = body
    DispatchQueue.main.async {
        MainActor.assumeIsolated { body() }
    }
}
