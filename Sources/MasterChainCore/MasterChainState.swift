import Foundation

/// A complete MasterChain setup for an audio interface ("meta preset"): routing, aux links,
/// volumes, every pair's effect chain with all settings, chain bypass, auto gain and colors.
/// Loads on any interface; pairs and channels it doesn't have are left out.
public struct MasterChainState: Codable, Equatable, Sendable {
    public static let fileExtension = "mcstate"
    public static let currentVersion = 1

    public var version: Int
    public var name: String
    /// The interface it was saved on (for information).
    public var deviceName: String
    /// Source per output channel (`ChannelSource` raw values).
    public var routes: [Int]
    /// Per pair: the pair it follows, or -1.
    public var follows: [Int]
    public var volumes: [PairVolume]
    /// Per pair: its effect chain (self-contained, like a saved chain).
    public var chains: [ChainPreset]
    public var chainBypassed: [Bool]
    public var autoGain: [Bool]
    public var colorCoding: Bool
    /// Pair index → color (preset name or "#RRGGBB").
    public var pairColors: [String: String]

    public init(name: String, deviceName: String, routes: [Int], follows: [Int], volumes: [PairVolume],
                chains: [ChainPreset], chainBypassed: [Bool], autoGain: [Bool],
                colorCoding: Bool, pairColors: [String: String]) {
        version = Self.currentVersion
        self.name = name
        self.deviceName = deviceName
        self.routes = routes
        self.follows = follows
        self.volumes = volumes
        self.chains = chains
        self.chainBypassed = chainBypassed
        self.autoGain = autoGain
        self.colorCoding = colorCoding
        self.pairColors = pairColors
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> MasterChainState {
        try JSONDecoder().decode(MasterChainState.self, from: data)
    }

    public static func fileName(for name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines).map { "/:\\\\".contains($0) ? "-" : $0 }
        let base = String(cleaned).isEmpty ? "State" : String(cleaned)
        return base + "." + fileExtension
    }
}
