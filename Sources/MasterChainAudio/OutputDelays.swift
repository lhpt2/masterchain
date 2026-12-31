import Foundation
import MasterChainFoundation
import MasterChainRust

/// Delay compensation: interfaces take different times to get the sound out (their converters,
/// drivers, what comes after them). A delay in ms per interface – and, with the advanced
/// option, per output of an interface – lines them up again. Saved per interface UID:
/// `["all": ms, "out3": ms, …]` (Settings → Audio → Delay compensation).
package enum DelayCompensation {
    private static let key = "outputDelays"
    /// The longest delay an output can get.
    package static let maxMS = 500.0

    @Default(key, [:]) package static var all: [String: [String: Double]]

    /// Delays per output too (Settings → Audio), not only per interface.
    @Default(Keys.delayPerOutput, false) package static var perOutput: Bool

    private static func outputKey(_ index: Int) -> String {
        "out\(index + 1)"
    }

    /// The delay of a whole interface, in ms.
    package static func interface(_ uid: String) -> Double {
        all[uid]?["all"] ?? 0
    }

    /// The delay of an interface's output (0-based) on top of the interface's, in ms.
    package static func output(_ uid: String, index: Int) -> Double {
        all[uid]?[outputKey(index)] ?? 0
    }

    package static func setInterface(_ uid: String, _ ms: Double) {
        set(uid, "all", ms)
    }

    package static func setOutput(_ uid: String, index: Int, _ ms: Double) {
        set(uid, outputKey(index), ms)
    }

    private static func set(_ uid: String, _ field: String, _ ms: Double) {
        var current = all
        var entry = current[uid] ?? [:]
        let value = min(max(ms, 0), maxMS)
        entry[field] = value > 0 ? value : nil
        current[uid] = entry.isEmpty ? nil : entry
        all = current
    }

    /// What the align button set per interface last time (ms). What you changed by hand since –
    /// the field minus this – is your correction (e.g. a Bluetooth speaker's latency that it
    /// doesn't report); the next alignment adds it again.
    @Default("outputDelaysAligned", [:]) package static var aligned: [String: Double]

    /// Your correction of an interface's aligned delay, in ms (0 if it was never aligned).
    package static func correction(_ uid: String) -> Double {
        guard let set = aligned[uid] else { return 0 }
        return interface(uid) - set
    }

    private static let excludedKey = "outputDelaysNotAligned"

    /// Interfaces ("uid") and outputs ("uid|out3") left out when aligning to the slowest.
    package static var notAligned: Set<String> {
        get { Set(Stored.defaults.stringArray(forKey: excludedKey) ?? []) }
        set { Stored.defaults.set(newValue.sorted(), forKey: excludedKey) }
    }

    package static func alignKey(_ uid: String, index: Int? = nil) -> String {
        index.map { "\(uid)|out\($0 + 1)" } ?? uid
    }

    package static func isAligned(_ uid: String, index: Int? = nil) -> Bool {
        !notAligned.contains(alignKey(uid, index: index))
    }

    package static func setAligned(_ uid: String, index: Int? = nil, _ on: Bool) {
        var set = notAligned
        if on { set.remove(alignKey(uid, index: index)) } else { set.insert(alignKey(uid, index: index)) }
        notAligned = set
    }

    /// What an interface's output (0-based) is delayed by in all, in ms.
    package static func total(_ uid: String, index: Int) -> Double {
        min(interface(uid) + (perOutput ? output(uid, index: index) : 0), maxMS)
    }

    /// The delays go with an interface recognized under another UID (on another USB port).
    package static func move(from old: String, to new: String) {
        var current = all
        guard let entry = current.removeValue(forKey: old), current[new] == nil else { return }
        current[new] = entry
        all = current
    }
}

/// The delays as the audio thread applies them, per MasterChain output (after the engine, on
/// what goes to the interface): a ring buffer per delayed output, allocated on the main thread
/// the first time it is needed and kept until the router goes (so the audio thread never sees
/// one freed). Delays change live; a changed one starts from silence.
package final class OutputDelays: @unchecked Sendable {
    /// Room for the longest delay at 192 kHz plus the largest I/O cycle.
    package static let capacity = Int(DelayCompensation.maxMS / 1000 * 192_000) + 8192
    private let rings = UnsafeMutablePointer<UnsafeMutablePointer<Float>?>.allocate(capacity: StereoRouter.maxChannels)
    /// Wanted delay per output, in frames (set on the main thread).
    private let delays = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    /// The delay the audio thread applies now, and where it writes (audio thread only).
    private let applied = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    private let positions = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)

    package init() {
        rings.initialize(repeating: nil, count: StereoRouter.maxChannels)
        delays.initialize(repeating: 0, count: StereoRouter.maxChannels)
        applied.initialize(repeating: 0, count: StereoRouter.maxChannels)
        positions.initialize(repeating: 0, count: StereoRouter.maxChannels)
    }

    /// The delays per output in frames (main thread). Outputs beyond the list: none.
    package func set(frames: [Int]) {
        for c in 0 ..< StereoRouter.maxChannels {
            let wanted = c < frames.count ? min(max(frames[c], 0), Self.capacity - 8192) : 0
            if wanted > 0, rings[c] == nil {
                let ring = UnsafeMutablePointer<Float>.allocate(capacity: Self.capacity)
                ring.initialize(repeating: 0, count: Self.capacity)
                rings[c] = ring
            }
            delays[c] = wanted
        }
    }

    /// Delays the outputs the engine wrote (audio thread).
    package func process(_ outputs: UnsafeMutablePointer<McOutput>, count: Int) {
        let capacity = Self.capacity
        for c in 0 ..< min(count, StereoRouter.maxChannels) {
            let delay = delays[c]
            if delay != applied[c] {
                // From silence: what the ring held belongs to another delay.
                if let ring = rings[c] {
                    memset(ring, 0, capacity * MemoryLayout<Float>.size)
                }
                applied[c] = delay
                positions[c] = 0
            }
            guard delay > 0, let ring = rings[c], let data = outputs[c].data else { continue }
            let stride = Int(outputs[c].stride)
            let frames = min(Int(outputs[c].frames), 8192)
            var position = positions[c]
            for i in 0 ..< frames {
                ring[position] = data[i * stride]
                var read = position - delay
                if read < 0 {
                    read += capacity
                }
                data[i * stride] = ring[read]
                position += 1
                if position == capacity {
                    position = 0
                }
            }
            positions[c] = position
        }
    }

    package func free() {
        for c in 0 ..< StereoRouter.maxChannels {
            rings[c]?.deallocate()
        }
        rings.deallocate()
        delays.deallocate()
        applied.deallocate()
        positions.deallocate()
    }
}
