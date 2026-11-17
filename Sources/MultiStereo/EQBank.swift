import Foundation
import MultiStereoCore
import os

/// EQ settings for one output channel, as computed on the main thread.
struct ChannelEQ {
    var sections: [Biquad]
    var preamp: Float
}

/// Per-channel EQ filters shared between the main thread and the real-time audio thread.
///
/// The main thread writes new settings into a "pending" area under a lock. The audio thread
/// never waits: at the start of each buffer it only *tries* to take the lock and, if that
/// works and something changed, copies the pending settings into its own "active" area.
/// If the lock is busy, it keeps using the previous settings for one more buffer.
final class EQBank {
    let channelCount: Int
    let bandCount = GraphicEQ.bandCount

    // Owned by the audio thread.
    private let activeSections: UnsafeMutablePointer<Biquad>
    private let activeEnabled: UnsafeMutablePointer<Bool>
    private let activePreamp: UnsafeMutablePointer<Float>
    private let state: UnsafeMutablePointer<BiquadState>

    // Shared, protected by `lock`.
    private let pendingSections: UnsafeMutablePointer<Biquad>
    private let pendingEnabled: UnsafeMutablePointer<Bool>
    private let pendingPreamp: UnsafeMutablePointer<Float>
    private let dirty: UnsafeMutablePointer<Bool>
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    init(channelCount: Int) {
        self.channelCount = channelCount
        let sectionCount = channelCount * GraphicEQ.bandCount

        activeSections = .allocate(capacity: sectionCount)
        activeSections.initialize(repeating: .identity, count: sectionCount)
        pendingSections = .allocate(capacity: sectionCount)
        pendingSections.initialize(repeating: .identity, count: sectionCount)
        state = .allocate(capacity: sectionCount)
        state.initialize(repeating: BiquadState(), count: sectionCount)

        activeEnabled = .allocate(capacity: channelCount)
        activeEnabled.initialize(repeating: false, count: channelCount)
        pendingEnabled = .allocate(capacity: channelCount)
        pendingEnabled.initialize(repeating: false, count: channelCount)
        activePreamp = .allocate(capacity: channelCount)
        activePreamp.initialize(repeating: 1, count: channelCount)
        pendingPreamp = .allocate(capacity: channelCount)
        pendingPreamp.initialize(repeating: 1, count: channelCount)

        dirty = .allocate(capacity: 1)
        dirty.initialize(to: false)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        [activeSections, pendingSections].forEach { $0.deallocate() }
        state.deallocate()
        [activeEnabled, pendingEnabled].forEach { $0.deallocate() }
        [activePreamp, pendingPreamp].forEach { $0.deallocate() }
        dirty.deallocate()
        lock.deallocate()
    }

    /// Main thread: sets the EQ per output channel (`nil` = no EQ). Missing channels get no EQ.
    func update(_ channels: [ChannelEQ?]) {
        os_unfair_lock_lock(lock)
        for c in 0..<channelCount {
            let eq = c < channels.count ? channels[c] : nil
            pendingEnabled[c] = eq != nil
            pendingPreamp[c] = eq?.preamp ?? 1
            for b in 0..<bandCount {
                let sections = eq?.sections ?? []
                pendingSections[c * bandCount + b] = b < sections.count ? sections[b] : .identity
            }
        }
        dirty.pointee = true
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread: picks up new settings if available, without ever blocking.
    @inline(__always)
    func syncFromMainThread() {
        guard os_unfair_lock_trylock(lock) else { return }
        if dirty.pointee {
            for c in 0..<channelCount {
                // Clear the filter memory when an EQ is switched on, so no stale state is heard.
                if pendingEnabled[c], !activeEnabled[c] {
                    for b in 0..<bandCount { state[c * bandCount + b] = BiquadState() }
                }
                activeEnabled[c] = pendingEnabled[c]
                activePreamp[c] = pendingPreamp[c]
            }
            activeSections.update(from: pendingSections, count: channelCount * bandCount)
            dirty.pointee = false
        }
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread: filters one output channel in place, if it has an EQ.
    @inline(__always)
    func process(channel: Int, data: UnsafeMutablePointer<Float>, stride: Int, frames: Int) {
        guard channel < channelCount, activeEnabled[channel] else { return }
        GraphicEQ.process(data, stride: stride, frames: frames,
                          sections: activeSections + channel * bandCount,
                          state: state + channel * bandCount,
                          count: bandCount,
                          preamp: activePreamp[channel])
    }
}
