import Foundation
import MasterChainRust

/// A 10-band graphic equalizer: one peaking filter per octave band.
public enum GraphicEQ {
    /// ISO octave center frequencies.
    public static let frequencies: [Double] = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let bandCount = 10
    public static let gainRange: ClosedRange<Double> = -12...12
    /// Default Q: a bandwidth of one octave.
    public static let q = 1.41
    /// Allowed Q values: very wide (about 4 octaves) to very narrow (about 1/6 octave).
    public static let qRange: ClosedRange<Double> = 0.3...8
    public static let defaultQs = Array(repeating: q, count: bandCount)

    public static func clampQ(_ q: Double) -> Double {
        q.isFinite ? min(max(q, qRange.lowerBound), qRange.upperBound) : Self.q
    }

    /// The response in dB, the preamp included, at these frequencies – the curve drawn. The
    /// filters are the Rust foundation's (`masterchain_core::eq`), the same that run.
    public static func curve(_ profile: EQProfile, at frequencies: [Double], sampleRate: Double) -> [Double] {
        var out = [Double](repeating: 0, count: frequencies.count)
        out.withUnsafeMutableBufferPointer { buffer in
            mc_eq_curve(profile.gains, profile.qs, min(profile.gains.count, profile.qs.count), profile.preamp,
                        sampleRate, frequencies, buffer.baseAddress, frequencies.count)
        }
        return out
    }

    /// Bandwidth in octaves for a peaking filter's Q (for display).
    public static func bandwidthInOctaves(q: Double) -> Double {
        // From Q = sqrt(2^N) / (2^N - 1), solved for N.
        2 / log(2) * asinh(1 / (2 * clampQ(q)))
    }

    /// Linear gain of a level in dB.
    public static func decibelsToGain(_ db: Double) -> Float {
        Float(pow(10, db / 20))
    }
}

/// A named EQ setting that can be assigned to output pairs.
public struct EQProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Gain in dB per band (see `GraphicEQ.frequencies`).
    public var gains: [Double]
    /// Q (filter width) per band; higher is narrower.
    public var qs: [Double]
    /// Gain in dB applied before the EQ (e.g. to avoid clipping when boosting).
    public var preamp: Double

    public init(id: UUID = UUID(),
                name: String,
                gains: [Double] = Array(repeating: 0, count: GraphicEQ.bandCount),
                qs: [Double] = GraphicEQ.defaultQs,
                preamp: Double = 0) {
        self.id = id
        self.name = name
        self.gains = gains
        self.qs = qs
        self.preamp = preamp
    }

    private enum CodingKeys: String, CodingKey { case id, name, gains, qs, preamp }

    /// Profiles saved before Q was adjustable have no `qs`; they get the default Q.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        gains = try c.decode([Double].self, forKey: .gains)
        qs = try c.decodeIfPresent([Double].self, forKey: .qs) ?? GraphicEQ.defaultQs
        preamp = try c.decodeIfPresent(Double.self, forKey: .preamp) ?? 0
    }
}

/// Curve presets for the EQ editor (gains in dB per band).
public enum EQCurve: String, CaseIterable, Sendable {
    case flat, bassBoost, trebleBoost, loudness, vocal, bassCut

    public var gains: [Double] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost: return [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
        case .trebleBoost: return [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]
        case .loudness: return [6, 4, 2, 0, -1, -1, 0, 2, 4, 5]
        case .vocal: return [-3, -2, -1, 0, 2, 3, 3, 2, 0, -1]
        case .bassCut: return [-12, -9, -6, -3, 0, 0, 0, 0, 0, 0]
        }
    }
}

public enum EQStorage {
    public static func encodeProfiles(_ profiles: [EQProfile]) -> Data? {
        try? JSONEncoder().encode(profiles)
    }

    public static func decodeProfiles(_ data: Data?) -> [EQProfile] {
        guard let data, let profiles = try? JSONDecoder().decode([EQProfile].self, from: data) else { return [] }
        // Repair entries with a wrong number of bands or invalid Qs.
        return profiles.map { profile in
            var p = profile
            p.gains = (0..<GraphicEQ.bandCount).map { $0 < profile.gains.count ? profile.gains[$0] : 0 }
            p.qs = (0..<GraphicEQ.bandCount).map {
                $0 < profile.qs.count ? GraphicEQ.clampQ(profile.qs[$0]) : GraphicEQ.q
            }
            return p
        }
    }
}

/// The 10-band EQ's settings as numbered "sliders", so its presets use the same format as the
/// JSFX plugins' (REAPER's RPL): sliders 0–9 are the band gains (dB), 10–19 the Qs, 20 the
/// preamp (dB).
public enum EQPresetSliders {
    public static let qOffset = GraphicEQ.bandCount
    public static let preampIndex = 2 * GraphicEQ.bandCount

    public static func sliders(of profile: EQProfile) -> [Int: Double] {
        var sliders: [Int: Double] = [preampIndex: profile.preamp]
        for band in 0..<GraphicEQ.bandCount {
            sliders[band] = band < profile.gains.count ? profile.gains[band] : 0
            sliders[qOffset + band] = band < profile.qs.count ? profile.qs[band] : GraphicEQ.q
        }
        return sliders
    }

    /// Applies preset sliders to a profile (name and ID stay). Missing values keep their default:
    /// 0 dB, the standard Q, no preamp. Values are clamped to the EQ's ranges.
    public static func apply(_ sliders: [Int: Double], to profile: inout EQProfile) {
        func clampGain(_ value: Double) -> Double {
            value.isFinite ? min(max(value, GraphicEQ.gainRange.lowerBound), GraphicEQ.gainRange.upperBound) : 0
        }
        profile.gains = (0..<GraphicEQ.bandCount).map { clampGain(sliders[$0] ?? 0) }
        profile.qs = (0..<GraphicEQ.bandCount).map { GraphicEQ.clampQ(sliders[qOffset + $0] ?? GraphicEQ.q) }
        profile.preamp = clampGain(sliders[preampIndex] ?? 0)
    }
}
