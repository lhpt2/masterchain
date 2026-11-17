import Foundation

/// Coefficients of one second-order IIR section (normalized, a0 = 1).
public struct Biquad: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2)
    }

    /// Passes the signal through unchanged.
    public static let identity = Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// Magnitude response in dB at `frequency`.
    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        // H(e^jw) = (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw)
        let numRe = b0 + b1 * cos(w) + b2 * cos(2 * w)
        let numIm = -(b1 * sin(w) + b2 * sin(2 * w))
        let denRe = 1 + a1 * cos(w) + a2 * cos(2 * w)
        let denIm = -(a1 * sin(w) + a2 * sin(2 * w))
        let magnitude = sqrt((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm))
        return 20 * log10(max(magnitude, 1e-12))
    }
}

/// Filter memory of one biquad section (transposed direct form II).
public struct BiquadState: Equatable, Sendable {
    public var z1: Double = 0
    public var z2: Double = 0
    public init() {}
}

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

    /// Peaking filter from Robert Bristow-Johnson's "Audio EQ Cookbook".
    public static func peaking(frequency: Double, gainDB: Double, q: Double = q, sampleRate: Double) -> Biquad {
        guard gainDB != 0, sampleRate > 0 else { return .identity }
        // Keep the center frequency safely below Nyquist (e.g. 16 kHz band at 32 kHz).
        let f = min(frequency, sampleRate * 0.45)
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * f / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let a0 = 1 + alpha / a
        return Biquad(b0: (1 + alpha * a) / a0,
                      b1: (-2 * cosW0) / a0,
                      b2: (1 - alpha * a) / a0,
                      a1: (-2 * cosW0) / a0,
                      a2: (1 - alpha / a) / a0)
    }

    /// One section per band. Missing gains count as 0 dB, missing Qs as the default Q;
    /// values are clamped to `gainRange` and `qRange`.
    public static func sections(gains: [Double], qs: [Double] = defaultQs, sampleRate: Double) -> [Biquad] {
        (0..<bandCount).map { band in
            let gain = band < gains.count ? min(max(gains[band], gainRange.lowerBound), gainRange.upperBound) : 0
            let q = band < qs.count ? clampQ(qs[band]) : Self.q
            return peaking(frequency: frequencies[band], gainDB: gain, q: q, sampleRate: sampleRate)
        }
    }

    /// Bandwidth in octaves for a peaking filter's Q (for display).
    public static func bandwidthInOctaves(q: Double) -> Double {
        // From Q = sqrt(2^N) / (2^N - 1), solved for N.
        2 / log(2) * asinh(1 / (2 * clampQ(q)))
    }

    /// Overall magnitude response in dB (sum of all sections), e.g. to draw the curve.
    public static func magnitudeDB(_ sections: [Biquad], at frequency: Double, sampleRate: Double) -> Double {
        sections.reduce(0) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
    }

    /// Filters one channel in place. Real-time safe: no allocations, no locks.
    ///
    /// - Parameters:
    ///   - data: first sample of the channel; samples are `stride` apart (interleaved buffers).
    ///   - sections/state: `count` sections and their filter memory.
    ///   - preamp: linear gain applied before filtering.
    public static func process(_ data: UnsafeMutablePointer<Float>,
                               stride: Int,
                               frames: Int,
                               sections: UnsafePointer<Biquad>,
                               state: UnsafeMutablePointer<BiquadState>,
                               count: Int,
                               preamp: Float) {
        guard frames > 0, stride > 0 else { return }
        for f in 0..<frames {
            var x = Double(data[f * stride] * preamp)
            for s in 0..<count {
                let c = sections[s]
                // Identity sections (0 dB bands) cost nothing.
                if c.b0 == 1, c.b1 == 0, c.b2 == 0, c.a1 == 0, c.a2 == 0 { continue }
                let y = c.b0 * x + state[s].z1
                state[s].z1 = c.b1 * x - c.a1 * y + state[s].z2
                state[s].z2 = c.b2 * x - c.a2 * y
                x = y
            }
            data[f * stride] = Float(x)
        }
    }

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

    public var isFlat: Bool { preamp == 0 && gains.allSatisfy { $0 == 0 } }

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

    /// EQ profile per output pair. Resized to `pairCount`; IDs of deleted profiles become `nil`.
    public static func decodeAssignments(_ saved: [String]?, pairCount: Int, validIDs: Set<UUID>) -> [UUID?] {
        (0..<max(0, pairCount)).map { pair in
            guard let saved, pair < saved.count, let id = UUID(uuidString: saved[pair]), validIDs.contains(id) else {
                return nil
            }
            return id
        }
    }

    public static func encodeAssignments(_ assignments: [UUID?]) -> [String] {
        assignments.map { $0?.uuidString ?? "" }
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
