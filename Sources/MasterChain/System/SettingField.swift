import Foundation
import MasterChainCore

/// Where a setting is (settings.cson, or the current scene) and how it reads there. Each state class lists its own
/// (`settingFields`, next to the class); `SettingsFile` writes and reads the file by them.
///
/// The file is grouped by subject – `general`, `audio`, `routing`, `colors`, `mixer`, `effects`,
/// `chains`, `scenes`, `display`, `windows`, `overview`, `remote` – with one block per audio
/// interface under `interfaces` (its routing, outputs, chains …) and the app's own bookkeeping
/// under `state`. Names are readable, with their unit where they have one (`volume_db`).
struct SettingField: Sendable {
    /// How the value reads in the file.
    enum Form {
        /// As it is (numbers, strings, booleans, lists, tables).
        case plain
        /// The app keeps it as JSON data; the file holds it as itself.
        case json
        /// The output pairs' volumes (JSON data of `[PairVolume]`): in dB, with mute, volume keys,
        /// mono.
        case outputVolumes
        /// macOS's per-app language list: the language chosen ("" for the system's).
        case language
        /// JSON data holding effect chains: in the file readable (`ReadableChains`) – JSFX
        /// sliders by name, plugins' own states as files in `plugin-states`.
        case chains
    }

    enum Place {
        /// At a path in the file (`["audio", "buffer_frames"]`).
        case path([String])
        /// Per audio interface (the value is a table by the interface's ID): under
        /// `interfaces.<ID>.<name>`.
        case interface(String)
    }

    /// Where it is kept.
    enum File: String, CaseIterable, Sendable {
        /// How MasterChain behaves: settings.cson.
        case settings
        /// What plays now – a scene's parts: routing, volumes, chains, mixes, windows,
        /// overview. In no settings file: current.mcscene holds it, as a scene
        /// (`CurrentSceneFile`).
        case current
        /// What MasterChain notes beside what plays – the mixer's layout, the scene loaded, its
        /// markers: current.mcscene's `state` block (the layout part in saved scenes too, with
        /// their windows).
        case state

        /// The settings files.
        static let files: [File] = [.settings]
    }

    let key: String
    let place: Place
    let form: Form
    let file: File

    /// A setting at a dotted path ("audio.buffer_frames").
    static func at(_ key: String, _ path: String, _ form: Form = .plain, in file: File = .settings) -> SettingField {
        SettingField(key: key, place: .path(path.split(separator: ".").map(String.init)), form: form, file: file)
    }

    /// A setting kept per audio interface, as `interfaces.<ID>.<name>`.
    static func perInterface(_ key: String, _ name: String, _ form: Form = .plain, in file: File = .current) -> SettingField {
        SettingField(key: key, place: .interface(name), form: form, file: file)
    }

    // MARK: Converting

    /// The lowest volume written in dB (silence).
    private static let silenceDB = -150.0

    /// The value as the file holds it (nil: none to write).
    func toFile(_ value: Any) -> Any? {
        switch form {
        case .plain:
            return JSONSerialization.isValidJSONObject([value]) ? value : nil
        case .json:
            guard let data = value as? Data else { return nil }
            return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        case .chains:
            guard let data = value as? Data,
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
            return ReadableChains.forFile(object)
        case .outputVolumes:
            guard let data = value as? Data, let volumes = try? JSONDecoder().decode([PairVolume].self, from: data) else { return nil }
            return volumes.map { volume -> [String: Any] in
                let gain = volume.level * volume.level
                return ["volume_db": gain > 0 ? (20 * log10(gain) * 100).rounded() / 100 : Self.silenceDB,
                        "muted": volume.muted, "volume_keys": volume.followsVolumeKeys, "mono": volume.mono]
            }
        case .language:
            return (value as? [String])?.first ?? ""
        }
    }

    /// The value as the app keeps it, from the file (nil: not one).
    func fromFile(_ value: Any) -> Any? {
        switch form {
        case .plain:
            return value is NSNull ? nil : value
        case .json:
            return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        case .chains:
            return try? JSONSerialization.data(withJSONObject: ReadableChains.fromFile(value), options: [.fragmentsAllowed])
        case .outputVolumes:
            guard let list = value as? [[String: Any]] else { return nil }
            let volumes = list.map { entry -> PairVolume in
                let db = (entry["volume_db"] as? NSNumber)?.doubleValue ?? 0
                return PairVolume(level: db <= Self.silenceDB ? 0 : min(sqrt(pow(10, db / 20)), 1),
                                  muted: entry["muted"] as? Bool ?? false,
                                  followsVolumeKeys: entry["volume_keys"] as? Bool ?? true,
                                  mono: entry["mono"] as? Bool ?? false)
            }
            return try? JSONEncoder().encode(volumes)
        case .language:
            guard let language = value as? String, !language.isEmpty else { return nil }
            return [language]
        }
    }
}
