import Foundation

/// Runs an action once, a moment after the last of a run of requests (a fader being dragged,
/// several changes in a row); `flush()` runs a pending one at once (before the data is read
/// back or the app quits).
@MainActor
final class Debouncer {
    private let delay: TimeInterval
    private var work: DispatchWorkItem?
    private var action: (@MainActor () -> Void)?

    init(delay: TimeInterval) {
        self.delay = delay
    }

    var isPending: Bool {
        action != nil
    }

    /// `action` a moment from now, instead of the one pending.
    func schedule(_ action: @escaping @MainActor () -> Void) {
        work?.cancel()
        self.action = action
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// The pending action now (nothing if none).
    func flush() {
        work?.cancel()
        work = nil
        guard let action else { return }
        self.action = nil
        action()
    }

    /// The pending action dropped.
    func cancel() {
        work?.cancel()
        work = nil
        action = nil
    }
}
