import Foundation
import MasterChainRust

/// REAPER's files: effect chains (`.RfxChain`) and the input mixer as tracks (`.RTrackTemplate`,
/// `.RPP`) – both ways. Made and read by the Rust foundation (`masterchain_core::reaper`, the
/// same on Linux); the values cross as JSON in this app's own format.
///
/// `.RfxChain` is MasterChain's own chain file too: one file REAPER reads, with all of the chain.
/// What REAPER uses: JSFX (path under REAPER's `Effects` folder, slider values), Audio Units
/// (maker, name, state), the built-in EQ as the JSFX `MasterChain/10-band EQ` (`eqJSFX`), bypass,
/// dry/wet (REAPER's own), gain staging (the JSFX `MasterChain/Gain` around the effect); what only
/// MasterChain uses (windows, full paths, Audio Unit codes) in `<MASTERCHAIN` blocks REAPER skips;
/// for the mixer the mixes as folder tracks (volume, pan, mute, solo, chain, hardware outputs),
/// their sources as the tracks inside (level, pan, mute, solo, chain; inputs as the track's
/// monitored input).
public enum Reaper {
    public static let chainExtension = "RfxChain"

    /// REAPER's resource folder: ~/Library/Application Support/REAPER.
    public static var resourceFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/REAPER", isDirectory: true)
    }

    /// A folder in REAPER's resource folder (FXChains, presets, Effects, TrackTemplates, OSC …),
    /// if REAPER is installed.
    public static func folder(_ name: String) -> URL? {
        FileManager.default.fileExists(atPath: resourceFolder.path) ? resourceFolder.appendingPathComponent(name, isDirectory: true) : nil
    }

    public static let trackTemplateExtension = "RTrackTemplate"
    public static let projectExtension = "RPP"
    /// Where the built-in EQ lives under REAPER's `Effects` folder.
    public static let eqJSFXPath = "MasterChain/10-band EQ"

    /// A chain read from an `.RfxChain`.
    public struct ImportedChain: Decodable, Sendable {
        public var chain: ChainPreset
        /// Effects of kinds MasterChain doesn't run (VST, …), left out.
        public var skipped: Int
    }

    /// The input mixer read from tracks.
    public struct ImportedMixer: Decodable, Sendable {
        public var mixer: MasterChainScene.Mixer
        public var skippedEffects: Int
        /// Tracks that are no source MasterChain knows (no audio input, no MasterChain data).
        public var skippedTracks: [String]
    }

    /// An `.RfxChain` file's text for a chain.
    public static func rfx(for chain: ChainPreset) -> String? {
        guard let json = try? JSONEncoder().encode(chain) else { return nil }
        return rustString(mc_reaper_chain_to_rfx(String(decoding: json, as: UTF8.self)))
    }

    /// A chain from an `.RfxChain` file's text (or a track's FX chain).
    public static func chain(fromRfx text: String, name: String) -> ImportedChain? {
        guard let json = rustString(mc_reaper_rfx_to_chain(text, name)), var imported = try? JSONDecoder().decode(ImportedChain.self, from: Data(json.utf8)) else { return nil }
        imported.skipped += imported.chain.skippedSlots
        return imported
    }

    /// The input mixer as a track template, or a whole project.
    public static func tracks(for mixer: MasterChainScene.Mixer, project: Bool) -> String? {
        guard let json = try? JSONEncoder().encode(mixer) else { return nil }
        return rustString(mc_reaper_mixer_to_tracks(String(decoding: json, as: UTF8.self), project))
    }

    /// A track template or project as an input mixer; tracks outside folders form a mix named
    /// `name`.
    public static func mixer(fromTracks text: String, name: String) -> ImportedMixer? {
        guard let json = rustString(mc_reaper_tracks_to_mixer(text, name)) else { return nil }
        return try? JSONDecoder().decode(ImportedMixer.self, from: Data(json.utf8))
    }

    /// A file name for a chain name: characters not allowed in file names are replaced.
    public static func chainFileName(for name: String) -> String {
        safeFileName(name, fallback: "Chain", extension: chainExtension)
    }

    /// The built-in EQ as a JSFX, for REAPER's `Effects/MasterChain/10-band EQ`.
    public static var eqJSFX: String {
        rustString(mc_reaper_eq_jsfx()) ?? ""
    }

    /// The gain staging as a JSFX, for REAPER's `Effects/MasterChain/Gain`: an effect's input
    /// and output gain are this plugin before and after it in a chain file, so REAPER plays the
    /// chain as MasterChain does.
    public static let gainJSFXPath = "MasterChain/Gain"
    public static var gainJSFX: String {
        rustString(mc_reaper_gain_jsfx()) ?? ""
    }

    // MARK: Presets (REAPER's presets/js-….ini)

    /// A JSFX preset as REAPER's preset files hold it: slider values and the plugin's own data.
    public struct Preset: Equatable, Sendable {
        public var name: String
        /// Slider index (0-based) → value.
        public var sliders: [Int: Double]
        /// The plugin's own data (`@serialize`).
        public var data: Data

        public init(name: String, sliders: [Int: Double], data: Data = Data()) {
            self.name = name
            self.sliders = sliders
            self.data = data
        }
    }

    /// A preset as its values cross to the Rust foundation (JSON).
    private struct PresetValues: Codable {
        var name: String
        var sliders: [String: Double]?
        var data: String?

        init(_ preset: Preset) {
            name = preset.name
            sliders = Dictionary(uniqueKeysWithValues: preset.sliders.map { (String($0.key), $0.value) })
            data = preset.data.isEmpty ? nil : preset.data.base64EncodedString()
        }

        var preset: Preset {
            Preset(name: name,
                   sliders: Dictionary(uniqueKeysWithValues: (sliders ?? [:]).compactMap { key, v in Int(key).map { ($0, v) } }),
                   data: data.flatMap { Data(base64Encoded: $0) } ?? Data())
        }
    }

    /// The presets in a preset file's text.
    public static func presets(fromINI text: String) -> [Preset] {
        guard let json = rustString(mc_reaper_presets_read(text)),
              let values = try? JSONDecoder().decode([PresetValues].self, from: Data(json.utf8)) else { return [] }
        return values.map { value in
            value.preset
        }
    }

    /// A preset file's text for presets.
    public static func ini(for presets: [Preset]) -> String {
        let values = presets.map { preset in
            PresetValues(preset)
        }
        guard let json = try? JSONEncoder().encode(values) else { return "" }
        return rustString(mc_reaper_presets_write(String(decoding: json, as: UTF8.self))) ?? ""
    }

    /// A preset library (`.rpl`, as REAPER exports and imports them) with all of its presets'
    /// data: its name and presets; nil if the text isn't one.
    public static func presets(fromLibrary text: String) -> (name: String, presets: [Preset])? {
        struct Library: Decodable { var name: String; var presets: [PresetValues] }
        guard let json = rustString(mc_rpl_read_presets(text)),
              let library = try? JSONDecoder().decode(Library.self, from: Data(json.utf8)) else { return nil }
        return (library.name, library.presets.map { value in
            value.preset
        })
    }

    /// A preset library's file text, named `name` (REAPER: "JS: loser/3BandEQ"), for presets.
    public static func library(named name: String, presets: [Preset]) -> String {
        let values = presets.map { preset in
            PresetValues(preset)
        }
        guard let json = try? JSONEncoder().encode(values) else { return "" }
        return rustString(mc_rpl_write_presets(name, String(decoding: json, as: UTF8.self))) ?? ""
    }

    // MARK: Audio Unit and CLAP presets (REAPER's presets/au-….ini, clap-….ini, .rpl)

    /// Which plugins' presets: their REAPER preset files differ.
    public enum PluginKind: String, Sendable {
        case audioUnit = "au"
        case clap
    }

    /// A preset of an Audio Unit (its property list) or a CLAP effect (its state).
    public struct StatePreset: Equatable, Sendable {
        public var name: String
        public var state: Data

        public init(name: String, state: Data) {
            self.name = name
            self.state = state
        }
    }

    private struct StateValues: Codable {
        var name: String
        var state: String

        init(_ preset: StatePreset) {
            name = preset.name
            state = preset.state.base64EncodedString()
        }

        var preset: StatePreset {
            StatePreset(name: name, state: Data(base64Encoded: state) ?? Data())
        }
    }

    private static func json(_ presets: [StatePreset]) -> String {
        let data = (try? JSONEncoder().encode(presets.map { StateValues($0) })) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The presets in a plugin's REAPER preset file.
    public static func statePresets(_ kind: PluginKind, fromINI text: String) -> [StatePreset] {
        guard let json = rustString(mc_plugin_presets_read(kind.rawValue, text)),
              let values = try? JSONDecoder().decode([StateValues].self, from: Data(json.utf8)) else { return [] }
        return values.map { $0.preset }
    }

    /// A plugin's REAPER preset file text for presets.
    public static func ini(_ kind: PluginKind, for presets: [StatePreset]) -> String {
        rustString(mc_plugin_presets_write(kind.rawValue, json(presets))) ?? ""
    }

    /// An Audio Unit's preset file name (`au-lkjb_Luftikus.ini`) from its manufacturer code and name.
    public static func presetFileName(audioUnitManufacturer manufacturer: String, name: String) -> String {
        rustString(mc_plugin_presets_file_name(PluginKind.audioUnit.rawValue, manufacturer, name)) ?? "au-preset.ini"
    }

    /// A CLAP effect's preset file name (`clap-michaelwillis_dragonfly_plate.ini`) from its ID.
    public static func presetFileName(clapID id: String) -> String {
        rustString(mc_plugin_presets_file_name(PluginKind.clap.rawValue, id, "")) ?? "clap-preset.ini"
    }

    /// A plugin's preset library (`.rpl`): its name and presets; nil if the text isn't one.
    public static func statePresets(_ kind: PluginKind, fromLibrary text: String) -> (name: String, presets: [StatePreset])? {
        struct Library: Decodable { var name: String; var presets: [StateValues] }
        guard let json = rustString(mc_plugin_rpl_read(kind.rawValue, text)),
              let library = try? JSONDecoder().decode(Library.self, from: Data(json.utf8)) else { return nil }
        return (library.name, library.presets.map { $0.preset })
    }

    /// A plugin's preset library file text, named `name` ("AU: Luftikus (lkjb)",
    /// "CLAP: Dragonfly Plate Reverb (Michael Willis)").
    public static func library(_ kind: PluginKind, named name: String, presets: [StatePreset]) -> String {
        rustString(mc_plugin_rpl_write(kind.rawValue, name, json(presets))) ?? ""
    }

    /// The name of a JSFX's preset file (`loser/3BandEQ` → `js-loser_3BandEQ.ini`), for its
    /// path under REAPER's Effects folder or a full path.
    public static func presetFileName(forJSFX path: String) -> String {
        rustString(mc_reaper_presets_file_name(path)) ?? "js-preset.ini"
    }

    /// The presets of a preset file (none if it doesn't exist).
    public static func loadPresets(_ url: URL) -> [Preset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return presets(fromINI: String(decoding: data, as: UTF8.self))
    }

    /// Writes a preset file (no presets: the file goes).
    public static func savePresets(_ presets: [Preset], to url: URL) throws {
        guard !presets.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(ini(for: presets).utf8).write(to: url, options: .atomic)
    }

    /// A JSFX path as a chain from REAPER names it (relative to its `Effects` folder), found in
    /// one of `folders`; the path as it is if it is absolute or isn't found.
    public static func resolveJSFX(_ path: String, in folders: [String]) -> String {
        guard !path.hasPrefix("/") else { return path }
        for folder in folders {
            for candidate in [path, path + ".jsfx"] {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(candidate)
                if FileManager.default.fileExists(atPath: url.path) {
                    return url.path
                }
            }
        }
        return path
    }

    /// The type, subtype and manufacturer codes an Audio Unit's state (a property list) names.
    public static func componentCodes(inState state: Data?) -> (type: UInt32, subtype: UInt32, manufacturer: UInt32)? {
        guard let state,
              let plist = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any],
              let type = (plist["type"] as? NSNumber)?.uint32Value,
              let subtype = (plist["subtype"] as? NSNumber)?.uint32Value,
              let manufacturer = (plist["manufacturer"] as? NSNumber)?.uint32Value else { return nil }
        return (type, subtype, manufacturer)
    }

    /// An Audio Unit's state as REAPER keeps it: an XML property list.
    public static func xmlState(_ state: Data?) -> Data? {
        guard let state,
              let plist = try? PropertyListSerialization.propertyList(from: state, format: nil) else { return state }
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? state
    }
}
