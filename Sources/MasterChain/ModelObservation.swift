import Combine
import Foundation
import Observation

/// Following the model (an `@Observable`) from AppKit code, outside SwiftUI views (which follow
/// what they read by themselves).
@MainActor
enum ModelObservation {
    /// Runs `apply` now and again whenever anything it read changes (on the main thread, after
    /// the change), until the returned token is cancelled or released.
    static func applying(_ apply: @escaping @MainActor () -> Void) -> AnyCancellable {
        let token = Token()
        token.run(read: apply, onChange: nil)
        return AnyCancellable { token.cancel() }
    }

    /// Calls `onChange` whenever anything `read` reads changes (not now), until the returned
    /// token is cancelled or released.
    static func changes(of read: @escaping @MainActor () -> Void, _ onChange: @escaping @MainActor () -> Void) -> AnyCancellable {
        let token = Token()
        token.run(read: read, onChange: onChange)
        return AnyCancellable { token.cancel() }
    }

    @MainActor
    private final class Token {
        private var active = true

        func cancel() { active = false }

        /// Tracks `read`; after a change, calls `onChange` (or `read` again when there is none)
        /// and tracks anew.
        func run(read: @escaping @MainActor () -> Void, onChange: (@MainActor () -> Void)?) {
            guard active else { return }
            withObservationTracking {
                read()
            } onChange: { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.active else { return }
                        if let onChange {
                            onChange()
                            self.run(read: read, onChange: onChange)
                        } else {
                            self.run(read: read, onChange: nil)
                        }
                    }
                }
            }
        }
    }
}
