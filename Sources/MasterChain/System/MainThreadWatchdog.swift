import Darwin
import Foundation
import os

/// Notes in the log when the main thread doesn't answer for a while (the menu bar can't open
/// then): what it was doing (the steps mark themselves, `during`) and where it hangs – its call
/// stack, taken with a signal to it. Five checks a second, on a thread of its own.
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

    /// Main thread.
    static func start() {
        mainThread = pthread_self()
        _ = stackFrames // allocated now, not in the signal handler
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in
            // Only what is safe in a signal handler: the return addresses into a buffer.
            guard let frames = MainThreadWatchdog.stackFrames else { return }
            MainThreadWatchdog.stackCount = backtrace(frames, Int32(MainThreadWatchdog.maxFrames))
        }
        action.sa_flags = SA_RESTART
        sigemptyset(&action.sa_mask)
        sigaction(SIGUSR2, &action, nil)
        queue.async { check() }
    }

    private static func check() {
        let sent = DispatchTime.now()
        let answered = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { answered.signal() }
        if answered.wait(timeout: .now() + limit) == .timedOut {
            // What it is doing now that it doesn't answer, and where.
            let what = current.withLock { $0 }
            let stack = mainStack()
            answered.wait()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
            Log.model.note("main thread blocked for %.0f ms (during: %@)\n%@", ms, what, stack)
        }
        queue.asyncAfter(deadline: .now() + 0.2) { check() }
    }

    // MARK: The main thread's call stack

    fileprivate static let maxFrames = 48
    private static var mainThread: pthread_t?
    fileprivate static var stackFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>? =
        UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxFrames)
    fileprivate static var stackCount: Int32 = -1

    /// The main thread's call stack now (function names), or why not.
    private static func mainStack() -> String {
        guard let mainThread, let frames = stackFrames else { return "(no stack)" }
        stackCount = -1
        pthread_kill(mainThread, SIGUSR2)
        // The handler runs on the main thread as soon as it can.
        for _ in 0..<50 where stackCount < 0 { usleep(2_000) }
        let count = Int(stackCount)
        guard count > 0, let symbols = backtrace_symbols(frames, Int32(count)) else {
            return "(no stack: the main thread didn't take the signal)"
        }
        defer { free(symbols) }
        // Without the handler's own frames.
        return (0..<count).compactMap { symbols[$0].map { String(cString: $0) } }
            .drop { $0.contains("MainThreadWatchdog") || $0.contains("_sigtramp") }
            .prefix(30)
            .joined(separator: "\n")
    }
}
