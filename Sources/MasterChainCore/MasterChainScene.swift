import Foundation

/// The parts of a scene that can be saved and loaded on their own.
public enum ScenePart: String, CaseIterable, Codable, Sendable {
    /// The outputs' routing and volumes.
    case outputs
    /// The output pairs' effect chains, their bypass and auto gain.
    case chains
    /// The input mixer: mixes, stereo mix, the sources' chains and input gains.
    case mixer
    /// What the stereo mix takes.
    case capture
    case colors
    case display
    /// Plugin and rack windows.
    case windows
    /// The overview window's columns, rows and mixer half (the view it shows).
    case overview
    /// Your own names for the interfaces' channels.
    case channelNames
}

/// A MasterChain scene: the complete setup for an audio interface ("meta preset"): routing, aux links,
/// volumes, every pair's effect chain with all settings, chain bypass, auto gain and colors.
/// Loads on any interface; pairs and channels it doesn't have are left out.
public struct MasterChainScene: Codable, Equatable, Sendable {
    public static let fileExtension = "mcscene"
    /// Saved by earlier versions (when scenes were called states); still loaded.
    public static let legacyFileExtension = "mcstate"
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
    /// Open rack windows (rack key "all" or "pair-N" → position, size, placement), if windows
    /// were saved with the scene. (The effects' own windows are stored in `chains`.)
    public var racks: [String: ChainPreset.RackWindowState]?
    /// Display settings, if saved with the scene.
    public var display: Display?
    /// Whose output is captured as the stereo mix. Missing in scenes of earlier versions: then
    /// loading leaves the current choice.
    public var capture: Capture?
    /// The input mixer: mixes, the stereo mix and the sources' chains. Missing in scenes of
    /// earlier versions: then loading leaves the mixer as it is.
    public var mixer: Mixer?
    /// MasterChain's settings (the settings window's), if saved with the scene.
    public var settings: Settings?
    /// A settings scene: only `settings`, `display` and the colors count – loading it leaves the
    /// routing, volumes, chains and mixes as they are.
    public var settingsOnly: Bool?
    /// The parts saved with it (`ScenePart` raw values); missing (scenes of earlier versions):
    /// all of them.
    public var parts: [String]?
    /// The overview's view (its columns and rows, the app's own format), if saved with it.
    public var overview: Data?
    /// Your own channel names, per interface (UID → "out3"/"in1" → name); missing in scenes of
    /// earlier versions (then the names stay as they are).
    public var channelNames: [String: [String: String]]?

    /// The parts it holds.
    public var savedParts: Set<ScenePart> {
        var saved = parts.map { Set($0.compactMap(ScenePart.init(rawValue:))) } ?? Set(ScenePart.allCases)
        if mixer == nil { saved.remove(.mixer) }
        if capture == nil { saved.remove(.capture) }
        if display == nil { saved.remove(.display) }
        if overview == nil { saved.remove(.overview) }
        if channelNames == nil { saved.remove(.channelNames) }
        if racks == nil && !chains.contains(where: { $0.slots.contains { $0.window != nil } }) { saved.remove(.windows) }
        return saved
    }

    /// MasterChain's settings, as the settings window shows them (each missing one: left as it is).
    public struct Settings: Codable, Equatable, Sendable {
        public var volumeKeys: Bool?
        public var distinctColors: Bool?
        public var showsAllOutputs: Bool?
        public var unlinkStereoPairs: Bool?
        public var mixerFaderShare: Double?
        public var mixerShowsIdleDevices: Bool?
        public var hideNonAudioJSFX: Bool?
        public var hideGraphicsOnlyJSFX: Bool?
        public var hideAppleAudioUnits: Bool?
        public var effectsWindowCurveHeight: Double?
        public var jsfxFolders: [String]?
        public var saveWindowsWithChains: Bool?
        public var restoreWindowsWithChains: Bool?
        public var rackWindowsWithChains: Bool?
        public var sceneIncludesWindows: Bool?
        public var sceneIncludesDisplay: Bool?
        /// "" (like the system), "en", "de".
        public var language: String?

        public init() {}
    }

    /// The input mixer as saved with a scene.
    public struct Mixer: Codable, Equatable, Sendable {
        public var mixes: [InputMix]
        /// The stereo mix's applications with settings of their own.
        public var stereoMix: InputMix
        public var stereoVolumeDB: Double
        public var stereoMuted: Bool
        /// Its balance (missing in scenes of earlier versions: the middle).
        public var stereoPan: Double?
        /// The chains the sources run through (self-contained, like a saved chain).
        public var chains: [SourceChainPreset]
        /// The sources' input gains in dB (before their chains), by chain key (missing in scenes
        /// of earlier versions: left as they are).
        public var inputGains: [String: Double]?

        public init(mixes: [InputMix], stereoMix: InputMix, stereoVolumeDB: Double, stereoMuted: Bool,
                    stereoPan: Double? = nil, chains: [SourceChainPreset], inputGains: [String: Double]? = nil) {
            self.inputGains = inputGains
            self.mixes = mixes
            self.stereoMix = stereoMix
            self.stereoVolumeDB = stereoVolumeDB
            self.stereoMuted = stereoMuted
            self.stereoPan = stereoPan
            self.chains = chains
        }
    }

    /// A source's chain in a scene: its key (`SourceChain.key`), its effects, bypass, auto gain.
    public struct SourceChainPreset: Codable, Equatable, Sendable {
        public var key: String
        public var chain: ChainPreset
        public var bypassed: Bool
        public var autoGain: Bool

        public init(key: String, chain: ChainPreset, bypassed: Bool, autoGain: Bool) {
            self.key = key
            self.chain = chain
            self.bypassed = bypassed
            self.autoGain = autoGain
        }
    }

    /// The captured device: `uid` empty for the system output (System Settings → Sound).
    public struct Capture: Codable, Equatable, Sendable {
        public var uid: String
        /// Its name when saved (for information).
        public var name: String

        public init(uid: String, name: String) {
            self.uid = uid
            self.name = name
        }

        public static let systemOutput = Capture(uid: "", name: "")
    }

    /// How MasterChain looks: window style, rack and menu views.
    public struct Display: Codable, Equatable, Sendable {
        public var glassWindows: Bool
        public var minimalTitleBars: Bool
        public var reduceGraphics: Bool
        public var rackCompact: Bool
        public var showGainStaging: Bool
        /// Raw value of the menu's effects view (compact / list / one plugin).
        public var menuEffectsMode: String

        public init(glassWindows: Bool, minimalTitleBars: Bool, reduceGraphics: Bool,
                    rackCompact: Bool, showGainStaging: Bool, menuEffectsMode: String) {
            self.glassWindows = glassWindows
            self.minimalTitleBars = minimalTitleBars
            self.reduceGraphics = reduceGraphics
            self.rackCompact = rackCompact
            self.showGainStaging = showGainStaging
            self.menuEffectsMode = menuEffectsMode
        }
    }

    public init(name: String, deviceName: String, routes: [Int], follows: [Int], volumes: [PairVolume],
                chains: [ChainPreset], chainBypassed: [Bool], autoGain: [Bool],
                colorCoding: Bool, pairColors: [String: String],
                racks: [String: ChainPreset.RackWindowState]? = nil, display: Display? = nil,
                capture: Capture? = nil, mixer: Mixer? = nil) {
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
        self.racks = racks
        self.display = display
        self.capture = capture
        self.mixer = mixer
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> MasterChainScene {
        try JSONDecoder().decode(MasterChainScene.self, from: data)
    }

    public static func fileName(for name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines).map { "/:\\\\".contains($0) ? "-" : $0 }
        let base = String(cleaned).isEmpty ? "Scene" : String(cleaned)
        return base + "." + fileExtension
    }
}
