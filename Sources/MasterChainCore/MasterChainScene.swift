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
    /// Every other setting – with all parts, a scene holds MasterChain's whole state.
    case settings
    /// What MasterChain starts with: the scene it loads at launch and the chains its pairs load
    /// (otherwise settings of the Mac; optional here).
    case launch
}

/// A MasterChain scene: the complete setup for an audio interface ("meta preset"): routing, aux links,
/// volumes, every pair's effect chain with all settings, chain bypass, auto gain and colors.
/// Loads on any interface; pairs and channels it doesn't have are left out.
public struct MasterChainScene: Codable, Equatable, Sendable {
    public static let fileExtension = "mcscene"
    public static let currentVersion = 1

    public var version: Int
    public var name: String
    /// The interface it was saved on (for information).
    public var deviceName: String
    /// Source per output channel (`ChannelSource` raw values).
    public var routes: [Int]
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
    /// Every setting no other part holds, as the settings file has them (`ScenePart.settings`):
    /// with all parts, the scene is MasterChain's whole state. Missing in earlier scenes.
    public var allSettings: [String: JSONValue]?
    public var mixer: Mixer?
    /// A settings scene: only `allSettings`, `display`, the colors and the channel names count –
    /// loading it leaves the routing, volumes, chains and mixes as they are.
    public var settingsOnly: Bool?
    /// The parts saved with it (`ScenePart` raw values); missing (scenes of earlier versions):
    /// all of them.
    public var parts: [String]?
    /// The overview's view (its columns and rows, the app's own format), if saved with it.
    public var overview: Data?
    /// Your own channel names, per interface (UID → "out3"/"in1" → name); missing in scenes of
    /// earlier versions (then the names stay as they are).
    public var channelNames: [String: [String: String]]?
    /// Per output pair: where it played when saved – an interface and its channel – so the scene
    /// finds its outputs on other hardware (`OutputHint`). The same as a Linux scene's `outputs`.
    /// Missing in earlier scenes.
    public var outputs: [OutputHint]?
    /// What MasterChain notes beside what plays: in the current scene all of it (the mixer's
    /// layout, the scene loaded, markers), in saved scenes with their windows the mixer's layout.
    /// Grouped like the settings file. Missing: as it is.
    public var state: [String: JSONValue]?
    /// What MasterChain starts with, if saved with the scene (`ScenePart.launch`).
    public var launch: Launch?

    /// The scene MasterChain loads at launch (its file name; nil: the last state) and the saved
    /// chains the pairs load then (pair number → chain file name).
    public struct Launch: Codable, Equatable, Sendable {
        public var scene: String?
        public var chains: [String: String]

        public init(scene: String?, chains: [String: String]) {
            self.scene = scene
            self.chains = chains
        }
    }

    /// Where an output pair played: the interface (by name, as the other system can match it; on
    /// the Mac also its ID) and its first channel (0-based: 0 → 1/2, 2 → 3/4). An empty
    /// `device`: nowhere (a placeholder) or the system output.
    public struct OutputHint: Codable, Equatable, Sendable {
        public var device: String
        public var channel: Int
        public var uid: String?

        public init(device: String, channel: Int, uid: String? = nil) {
            self.device = device
            self.channel = channel
            self.uid = uid
        }
    }

    /// The parts it holds.
    public var savedParts: Set<ScenePart> {
        // (scenes of earlier versions: all parts they had; the launch choice is newer)
        var saved = parts.map { Set($0.compactMap(ScenePart.init(rawValue:))) } ?? Set(ScenePart.allCases).subtracting([.launch])
        if mixer == nil {
            saved.remove(.mixer)
        }
        if capture == nil {
            saved.remove(.capture)
        }
        if display == nil {
            saved.remove(.display)
        }
        if overview == nil {
            saved.remove(.overview)
        }
        if channelNames == nil {
            saved.remove(.channelNames)
        }
        if allSettings == nil {
            saved.remove(.settings)
        }
        if launch == nil {
            saved.remove(.launch)
        }
        if racks == nil, !chains.contains(where: { $0.slots.contains { $0.window != nil } }) {
            saved.remove(.windows)
        }
        return saved
    }

    /// The input mixer as saved with a scene.
    public struct Mixer: Codable, Equatable, Sendable {
        public var mixes: [InputMix]
        /// The chains the sources run through (self-contained, like a saved chain).
        public var chains: [SourceChainPreset]
        /// The sources' input gains in dB (before their chains), by chain key.
        public var inputGains: [String: Double]
        /// The mixes new applications go to (missing in earlier scenes: as they are).
        public var newApplicationsTo: [UUID]?
        /// The mix docked on the mixer's left ("" in the file: none; missing: as it is).
        public var dockedMix: String?
        /// The sources played with their polarity inverted, by chain key (missing: as they are).
        public var invertedSources: [String]?
        /// The default chains for new mixes and outputs ("mix", "pre", "post" → a saved chain's
        /// file name; missing: as they are).
        public var outputDefaultChains: [String: String]?

        public init(mixes: [InputMix], chains: [SourceChainPreset], inputGains: [String: Double] = [:]) {
            self.inputGains = inputGains
            self.mixes = mixes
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
    }

    /// How MasterChain looks: window style, rack and menu views.
    public struct Display: Codable, Equatable, Sendable {
        public var glassWindows: Bool
        public var minimalTitleBars: Bool
        public var reduceGraphics: Bool
        public var showGainStaging: Bool
        /// Raw value of the menu's effects view (compact / list / one plugin).
        public var menuEffectsMode: String
        /// The effect shown per chain in the menu's one-plugin view ("<slot ID>|<place>").
        public var menuSelectedEffects: [String: String]?
        /// The outputs whose effects the menu leaves out (pair numbers, comma-separated).
        public var menuHiddenOutputs: String?
        /// The effects view per chain, where it differs from `menuEffectsMode`.
        public var menuEffectsModes: [String: String]?

        public init(glassWindows: Bool, minimalTitleBars: Bool, reduceGraphics: Bool,
                    showGainStaging: Bool, menuEffectsMode: String)
        {
            self.glassWindows = glassWindows
            self.minimalTitleBars = minimalTitleBars
            self.reduceGraphics = reduceGraphics
            self.showGainStaging = showGainStaging
            self.menuEffectsMode = menuEffectsMode
        }
    }

    public init(name: String, deviceName: String, routes: [Int], volumes: [PairVolume],
                chains: [ChainPreset], chainBypassed: [Bool], autoGain: [Bool],
                colorCoding: Bool, pairColors: [String: String],
                racks: [String: ChainPreset.RackWindowState]? = nil, display: Display? = nil,
                capture: Capture? = nil, mixer: Mixer? = nil)
    {
        version = Self.currentVersion
        self.name = name
        self.deviceName = deviceName
        self.routes = routes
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

    /// A scene from its file (CSON; JSON of earlier versions too).
    public static func decode(_ data: Data) throws -> MasterChainScene {
        try CSON.decode(MasterChainScene.self, from: data)
    }

    /// The scene as its file holds it (CSON); `updating` the file as it is (its comments stay).
    public func fileData(updating original: String? = nil) throws -> Data {
        try Data(CSON.text(self, updating: original).utf8)
    }

    public static func fileName(for name: String) -> String {
        safeFileName(name, fallback: "Scene", extension: fileExtension)
    }
}

extension MasterChainScene {
    /// The parts a load applies: what it has of `chosen` (nil: all of it, with the display and
    /// windows only as the settings say). `withoutRestart`: nothing that would set the audio up
    /// anew – none of the other settings, no other capture than `runningCapture` (the one
    /// running; nil: not running, then any capture is fine).
    public func partsToLoad(chosen: Set<ScenePart>?, includesDisplay: Bool, includesWindows: Bool,
                            withoutRestart: Bool, runningCapture: String?) -> Set<ScenePart> {
        var parts = savedParts.intersection(chosen ?? Set(ScenePart.allCases))
        if chosen == nil {
            if !includesDisplay {
                parts.remove(.display)
            }
            if !includesWindows {
                parts.remove(.windows)
            }
        }
        if withoutRestart {
            parts.remove(.settings)
            if let capture, let runningCapture, capture.uid != runningCapture {
                parts.remove(.capture)
            }
        }
        return parts
    }
}

extension MasterChainScene.Mixer {
    /// The chain keys of its sources and saved chains.
    public var sourceKeys: Set<String> {
        Set(chains.map(\.key)).union(mixes.flatMap(\.sources).map(\.chainKey))
    }

    /// Its mixes, with `safe` ones (Recall Safe) in their place, or added where it lacks them.
    public func mixes(keeping safe: [InputMix]) -> [InputMix] {
        var all = mixes.map { mix in safe.first { $0.id == mix.id } ?? mix }
        for mix in safe where !all.contains(where: { $0.id == mix.id }) {
            all.append(mix)
        }
        return Array(all.prefix(InputMix.maxMixes))
    }

    /// The input gains after loading it: those of `keys` from it (0 dB left out), the others
    /// as in `current`.
    public func inputGains(over current: [String: Double], replacing keys: Set<String>) -> [String: Double] {
        var all = current.filter { !keys.contains($0.key) }
        for (key, db) in inputGains where abs(db) >= 0.05 {
            all[key] = db
        }
        return all
    }
}

extension ChainPreset {
    /// Without Audio Units' internal state.
    public func withoutUnitStates() -> ChainPreset {
        var chain = self
        chain.slots = chain.slots.map { slot in
            var slot = slot
            if case let .audioUnit(component, _) = slot.effect {
                slot.effect = .audioUnit(component, state: nil)
            }
            return slot
        }
        return chain
    }
}

extension MasterChainScene {
    /// Without Audio Units' internal state: it is copied in now and then and may differ in its
    /// bytes without a change (for comparing scenes).
    public func withoutUnitStates() -> MasterChainScene {
        var scene = self
        scene.chains = chains.map { $0.withoutUnitStates() }
        if var mixer = scene.mixer {
            mixer.chains = mixer.chains.map { var c = $0; c.chain = c.chain.withoutUnitStates(); return c }
            scene.mixer = mixer
        }
        return scene
    }
}
