import Foundation
import MasterChainCore

/// Where a setting is (settings.cson, or the current scene) and how it reads there. Each state class lists its own
/// (`settingFields`, next to the class); `SettingsFile` writes and reads the file by them.
///
/// The file is grouped by subject – `general`, `audio`, `routing`, `colors`, `mixer`, `effects`,
/// `chains`, `scenes`, `launch`, `display`, `windows`, `overview`, `remote`. Names are readable,
/// with their unit where they have one (`volume_db`).
package struct SettingField: Sendable {
    /// How the value reads in the file.
    package enum Form {
        /// As it is (numbers, strings, booleans, lists, tables).
        case plain
        /// The app keeps it as JSON data; the file holds it as itself.
        case json
        /// macOS's per-app language list: the language chosen ("" for the system's).
        case language
    }

    /// Where it is kept.
    package enum File: String, CaseIterable, Sendable {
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
        package static let files: [File] = [.settings]
    }

    package let key: String
    /// Its place in the file (`["audio", "buffer_frames"]`).
    package let path: [String]
    package let form: Form
    package let file: File

    /// A setting at a dotted path ("audio.buffer_frames").
    package static func at(_ key: String, _ path: String, _ form: Form = .plain, in file: File = .settings) -> SettingField {
        SettingField(key: key, path: path.split(separator: ".").map(String.init), form: form, file: file)
    }

    // MARK: Converting

    /// The value as the file holds it (nil: none to write).
    package func toFile(_ value: Any) -> Any? {
        switch form {
        case .plain:
            return JSONSerialization.isValidJSONObject([value]) ? value : nil
        case .json:
            guard let data = value as? Data else { return nil }
            return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        case .language:
            return (value as? [String])?.first ?? ""
        }
    }

    /// The value as the app keeps it, from the file (nil: not one).
    package func fromFile(_ value: Any) -> Any? {
        switch form {
        case .plain:
            return value is NSNull ? nil : value
        case .json:
            return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        case .language:
            guard let language = value as? String, !language.isEmpty else { return nil }
            return [language]
        }
    }
}
