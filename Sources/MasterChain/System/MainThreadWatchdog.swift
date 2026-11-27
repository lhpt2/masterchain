import Foundation
import os

/// Notes in the log when the main thread doesn't answer for a while (the menu bar can't open
/// then), with what it was doing: the steps mark themselves (`during`). Five checks a second, on
/// a thread of its own.
enum MainThreadWatchdog {
    private static let current = OSAllocatedUnfairLock<String>(initialState: "nothing marked")
    private static let queue = DispatchQueue(label: "de.masterchain.watchdog", qos: .utility)
    /// Longer than this without an answer is noted.
    private static let limit = 0.25

    /// Runs `work` (main thread) marked as `what`.
    @discardableResult
    static func during<T>(_ what: String, _ work: () throws -> T) rethrows -> T {
        let before = current.withLock { old -> String in
            let previous = old
            old = what
            return previous
        }
        defer { current.withLock { $0 = before } }
        return try work()
    }

    static func start() {
        queue.async { check() }
    }

    private static func check() {
        let sent = DispatchTime.now()
        let answered = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { answered.signal() }
        if answered.wait(timeout: .now() + limit) == .timedOut {
            // What it is doing now that it doesn't answer.
            let what = current.withLock { $0 }
            answered.wait()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
            Log.model.note("main thread blocked for %.0f ms (during: %@)", ms, what)
        }
        queue.asyncAfter(deadline: .now() + 0.2) { check() }
    }
}
