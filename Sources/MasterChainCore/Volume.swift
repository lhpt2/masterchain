import Foundation
import MasterChainRust

/// Volume settings of one output pair (1/2, 3/4, …; an odd last channel is its own "pair").
public struct PairVolume: Codable, Equatable, Sendable {
    /// Slider position 0…1 (mapped to gain with `Volume.gain(forLevel:)`).
    public var level: Double
    public var muted: Bool
    /// Whether the keyboard volume keys change this pair.
    public var followsVolumeKeys: Bool
    /// Played in mono ((L + R) / 2 on both, after its chain): to check the mix.
    public var mono: Bool
    /// A brickwall limiter after the volume: its ceiling in dBFS (nil: off).
    public var limitDB: Double?
    /// Split into two mono strips (advanced mode): the left channel at `level`/`muted`, the
    /// right one at `rightLevel`/`rightMuted`.
    public var split: Bool = false
    public var rightLevel: Double = 1
    public var rightMuted: Bool = false

    /// A channel's level and mute (0: left, 1: right), as split or not.
    public func level(channel: Int, split: Bool) -> Double {
        split && channel % 2 == 1 ? rightLevel : level
    }

    public func muted(channel: Int, split: Bool) -> Bool {
        split && channel % 2 == 1 ? rightMuted : muted
    }

    /// The limiter's ceilings to choose from, in dBFS.
    public static let limitRange: ClosedRange<Double> = -24 ... 0

    public init(level: Double = 1, muted: Bool = false, followsVolumeKeys: Bool = true, mono: Bool = false, limitDB: Double? = nil) {
        self.limitDB = limitDB
        self.level = level
        self.muted = muted
        self.followsVolumeKeys = followsVolumeKeys
        self.mono = mono
    }

    private enum CodingKeys: String, CodingKey { case level, muted, followsVolumeKeys, mono, limitDB, split, rightLevel, rightMuted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decodeIfPresent(Double.self, forKey: .level) ?? 1
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        followsVolumeKeys = try c.decodeIfPresent(Bool.self, forKey: .followsVolumeKeys) ?? true
        mono = try c.decodeIfPresent(Bool.self, forKey: .mono) ?? false
        limitDB = try c.decodeIfPresent(Double.self, forKey: .limitDB)
        split = try c.decodeIfPresent(Bool.self, forKey: .split) ?? false
        rightLevel = try c.decodeIfPresent(Double.self, forKey: .rightLevel) ?? 1
        rightMuted = try c.decodeIfPresent(Bool.self, forKey: .rightMuted) ?? false
    }
}

public enum VolumeKey: Sendable {
    case up, down, mute
}

public enum Volume {
    /// Same step sizes as macOS: 16 steps, or 64 with Option+Shift.
    public static let step = 1.0 / 16
    public static let fineStep = 1.0 / 64

    /// Maps a slider level to a linear gain. Squared, so the slider feels roughly even
    /// to the ear (0.5 ≈ -12 dB) instead of doing almost nothing in its upper half.
    public static func gain(forLevel level: Double) -> Float {
        mc_volume_gain(level)
    }

    public static func pairCount(channelCount: Int) -> Int {
        (max(0, channelCount) + 1) / 2
    }

    /// "1/2", "3/4", … or just "5" for an odd last channel.
    public static func pairLabel(pair: Int, channelCount: Int) -> String {
        let first = pair * 2 + 1
        return first + 1 <= channelCount ? "\(first)/\(first + 1)" : "\(first)"
    }

    /// Gain per output channel. Channels of pairs without an entry play at full gain.
    /// With `splitting`, split pairs play each channel at its own level (advanced mode).
    public static func channelGains(_ pairs: [PairVolume], channelCount: Int, splitting: Bool = false) -> [Float] {
        (0 ..< max(0, channelCount)).map { channel in
            let pair = channel / 2
            guard pair < pairs.count else { return 1 }
            let split = splitting && pairs[pair].split
            return pairs[pair].muted(channel: channel, split: split) ? 0 : gain(forLevel: pairs[pair].level(channel: channel, split: split))
        }
    }

    /// Applies a volume key press to all pairs that follow the volume keys.
    ///
    /// Up/down move one step and unmute (like macOS). Mute mutes all those pairs, or
    /// unmutes them all if they are already all muted.
    public static func apply(_ key: VolumeKey, fine: Bool = false, to pairs: [PairVolume]) -> [PairVolume] {
        let controlled = pairs.indices.filter { pairs[$0].followsVolumeKeys }
        guard !controlled.isEmpty else { return pairs }
        var result = pairs

        switch key {
        case .mute:
            let mute = controlled.contains { !pairs[$0].muted }
            for i in controlled {
                result[i].muted = mute
            }
        case .up, .down:
            let size = fine ? fineStep : step
            let direction: Double = key == .up ? 1 : -1
            for i in controlled {
                // Snap to the step grid first so levels set with the slider don't drift.
                let steps = (pairs[i].level / size).rounded() + direction
                result[i].level = min(max(steps * size, 0), 1)
                result[i].muted = false
            }
        }
        return result
    }

    /// Level and mute state to show in the on-screen display: the loudest controlled pair,
    /// muted only if all controlled pairs are muted. `nil` if no pair follows the keys.
    public static func summary(_ pairs: [PairVolume]) -> (level: Double, muted: Bool)? {
        let controlled = pairs.filter(\.followsVolumeKeys)
        guard let maxLevel = controlled.map(\.level).max() else { return nil }
        return (maxLevel, controlled.allSatisfy(\.muted))
    }

    public static func encode(_ pairs: [PairVolume]) -> Data? {
        try? JSONEncoder().encode(pairs)
    }

    /// Adapts saved settings to the current pair count: missing pairs get defaults
    /// (full level, not muted, following the keys), surplus pairs are dropped.
    public static func decode(_ data: Data?, pairCount: Int) -> [PairVolume] {
        let saved = data.flatMap { try? JSONDecoder().decode([PairVolume].self, from: $0) } ?? []
        return (0 ..< max(0, pairCount)).map { $0 < saved.count ? saved[$0] : PairVolume() }
    }
}
