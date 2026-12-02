import AppKit
import Foundation
import MasterChainCore

/// MasterChain's settings as a CSON file people can read and edit,
/// ~/Library/Application Support/MasterChain/settings.cson: how MasterChain behaves (the settings
/// window's, rules, remote control …). Everything else – what plays now and what MasterChain
/// notes beside it (`SettingField.File.state`) – is `current.mcscene`, a scene
/// (`CurrentSceneFile`); `stateValues` / `apply(state:)` hand the notes to it.
/// Plugins' opaque states are files in `plugin-states`.
///
/// The files are what counts: it is read at launch (before anything reads a setting), written a
/// moment after every change – updated in place, so comments and layout written by hand stay –
/// and read again when it is changed from outside. UserDefaults stays as the app's working copy
/// (what its views and settings bind to); macOS's own keys there aren't MasterChain's and stay out.
///
/// The file is grouped by subject, with readable names: where each setting is, and how it reads
/// there, is declared next to the state it belongs to (`settingFields`, see `SettingField`).
/// What isn't declared is under `other` by its internal key (values the app keeps as data there
/// as themselves, listed in `jsonData`, or base64, listed in `base64Data`).
///
/// A settings.cson of an earlier format (without `version: 3`) is neither read nor written (nor
/// the other files):
/// `masterchain-convert mac-settings` converts it (and the scenes) – a program of its own, in
/// the app bundle beside MasterChain.
@MainActor
enum SettingsFile {
    static var url: URL { fileURL(for: .settings) }
    static func fileURL(for file: SettingField.File) -> URL { AppFolders.base.appendingPathComponent(file.rawValue + ".cson") }
    /// The files' format.
    static let version = 3

    /// Every declared setting, by its internal key.
    private static let fields: [String: SettingField] = Dictionary(
        (AudioState.settingFields + EffectState.settingFields + MixerState.settingFields
            + ViewState.settingFields + RemoteControl.settingFields).map { ($0.key, $0) },
        uniquingKeysWith: { first, _ in first })

    private static let defaults = UserDefaults.standard
    private static var lastWritten: [SettingField.File: String] = [:]
    private static var applying = false
    private static var observer: NSObjectProtocol?
    private static var watchers: [SettingField.File: DispatchSourceFileSystemObject] = [:]
    private static var pending: DispatchWorkItem?
    /// Quitting: changes are written at once (what is saved at quit gets into the file).
    private static var terminating = false
    private static var quitObserver: NSObjectProtocol?
    /// The file is of another format: left alone (not read, not written) until converted.
    private(set) static var otherFormat: Int?

    /// Keys of macOS and its frameworks, not MasterChain's (the app's language is: macOS keeps a
    /// per-app choice under "AppleLanguages").
    private static func isOwn(_ key: String) -> Bool {
        if key == Keys.appleLanguages { return true }
        // in the working copy only (current.mcscene's digest: it can't be in the file it digests)
        if key == Keys.currentSceneDigest { return false }
        return !["NS", "Apple", "com.apple", "AK", "WebKit", "MSApp", "_", "NavPanel", "PKSecure"].contains { key.hasPrefix($0) }
            && key != jsonDataKey && key != base64DataKey
    }

    /// What the other parts of a scene hold (`ScenePart`), and MasterChain's bookkeeping: not in a
    /// scene's settings.
    static let notSceneSettings: Set<String> = [
        // outputs, chains, mixer, capture, colors
        Keys.routes, Keys.volumes, Keys.effects, Keys.chainBypass, Keys.chainAutoGain, Keys.eqProfiles,
        Keys.loadedChains, Keys.inputMixes, Keys.sourceInputGains, Keys.newAppMixIDs,
        Keys.dockedMixID, Keys.capture, Keys.colorCodePairs, Keys.pairColors,
        // display, windows, overview, channel names
        WindowGlass.defaultsKey, PairWindowTint.minimalTitleBarsKey, GraphicsLoad.defaultsKey,
        Keys.showGainStaging, Keys.menuEffectsMode, Keys.openPluginWindows, Keys.rackOpen,
        Keys.rackPlacement, Keys.pluginWindowPlacement, Keys.overviewColumns, Keys.overviewShowsMixer,
        Keys.overviewMixerHeight, Keys.channelNamesToDevice,
        // bookkeeping
        Keys.running, Keys.auCrashedAtQuit, Keys.auReadingStateAtQuit, Keys.channelNamesWritten,
        Keys.currentStates, Keys.startupStates, Keys.sceneFingerprints, Keys.sampleRateRestarts, Keys.device,
        Keys.menuSelectedSlots, Keys.mixerTab, "masterChainAddedDevices", "masterChainDeviceNames",
    ]

    /// The settings for a scene (`ScenePart.settings`): all but what other parts hold, grouped
    /// as in the file.
    static func sceneSettings() -> [String: JSONValue] {
        grouped(ownValues().filter { !notSceneSettings.contains($0.key) }, in: .settings).compactMapValues { JSONValue(plain: $0) }
    }

    /// A scene's settings taken over (only the ones it has; the others stay). Settings of an
    /// earlier format (scenes not converted) are not. Returns whether anything changed.
    @discardableResult
    static func apply(sceneSettings: [String: JSONValue]) -> Bool {
        let file = sceneSettings.mapValues(\.plain)
        guard formatVersion(file) == version else { return false }
        let before = ownValues()
        var changed = false
        applying = true
        for (key, value) in flat(file, in: .settings) where isOwn(key) && !notSceneSettings.contains(key) {
            if let old = before[key] as AnyObject?, old.isEqual(value) { continue }
            defaults.set(value, forKey: key)
            changed = true
        }
        applying = false
        if changed { write() }
        return changed
    }

    /// What MasterChain notes beside what plays (`SettingField.File.state`), grouped as a
    /// scene's `state` block holds it; `layoutOnly`: only the mixer's layout (for saved scenes).
    static func stateValues(layoutOnly: Bool) -> [String: JSONValue] {
        var own = ownValues().filter { fields[$0.key]?.file == .state }
        if layoutOnly { own = own.filter { layoutKeys.contains($0.key) } }
        var values = grouped(own, in: .state)
        values[versionKey] = nil
        return values.compactMapValues { JSONValue(plain: $0) }
    }

    /// A scene's `state` block taken over (what it has; the rest stays).
    static func apply(state: [String: JSONValue]) {
        applying = true
        for (key, value) in flat(state.mapValues(\.plain), in: .state) { defaults.set(value, forKey: key) }
        applying = false
        onChange?()
    }

    /// The part of the state saved scenes hold (with their windows): the mixer's layout.
    private static let layoutKeys: Set<String> = [Keys.mixerStripWidths, Keys.mixerHiddenViews, Keys.mixerTab]

    private static let versionKey = "version"
    private static let interfacesKey = "interfaces"
    private static let otherKey = "other"
    private static let jsonDataKey = "jsonData"
    private static let base64DataKey = "base64Data"

    private static func formatVersion(_ file: [String: Any]) -> Int? {
        (file[versionKey] as? NSNumber)?.intValue
    }

    // MARK: The file's layout

    /// Which file a setting is in (undeclared ones: settings.cson's `other`).
    private static func file(of key: String) -> SettingField.File { fields[key]?.file ?? .settings }

    /// Settings by internal key, grouped as `target` holds them (only its own).
    static func grouped(_ own: [String: Any], in target: SettingField.File) -> [String: Any] {
        var file: [String: Any] = [versionKey: version]
        var other: [String: Any] = [:]
        for (key, value) in own where Self.file(of: key) == target {
            guard let field = fields[key] else {
                other[key] = value
                continue
            }
            switch field.place {
            case .path(let path):
                if let converted = field.toFile(value) { set(&file, path, converted) }
            case .interface(let name):
                for (id, value) in value as? [String: Any] ?? [:] {
                    if let converted = field.toFile(value) { set(&file, [interfacesKey, id, name], converted) }
                }
            }
        }
        let others = fileValues(other)
        if !others.isEmpty { file[otherKey] = others }
        return file
    }

    /// `target`'s settings by internal key.
    static func flat(_ file: [String: Any], in target: SettingField.File) -> [String: Any] {
        var own: [String: Any] = [:]
        let interfaces = file[interfacesKey] as? [String: Any] ?? [:]
        for field in fields.values where field.file == target {
            switch field.place {
            case .path(let path):
                if let value = value(in: file, at: path), let converted = field.fromFile(value) { own[field.key] = converted }
            case .interface(let name):
                var table: [String: Any] = [:]
                for (id, block) in interfaces {
                    if let value = (block as? [String: Any])?[name], let converted = field.fromFile(value) { table[id] = converted }
                }
                if !table.isEmpty { own[field.key] = table }
            }
        }
        var other = target == .settings ? file[otherKey] as? [String: Any] ?? [:] : [:]
        restoreData(&other)
        for (key, value) in other where fields[key] == nil && !(value is NSNull) { own[key] = value }
        return own
    }

    private static func set(_ object: inout [String: Any], _ path: [String], _ value: Any) {
        guard let first = path.first else { return }
        if path.count == 1 {
            object[first] = value
            return
        }
        var nested = object[first] as? [String: Any] ?? [:]
        set(&nested, Array(path.dropFirst()), value)
        object[first] = nested
    }

    private static func value(in object: [String: Any], at path: [String]) -> Any? {
        guard let first = path.first, let value = object[first] else { return nil }
        return path.count == 1 ? value : (value as? [String: Any]).flatMap { Self.value(in: $0, at: Array(path.dropFirst())) }
    }

    // MARK: Reading

    /// MasterChain's own values in UserDefaults (as saved, without registered defaults).
    private static func ownValues() -> [String: Any] {
        let all = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? defaults.dictionaryRepresentation()
        return all.filter { isOwn($0.key) }
    }

    /// Reads the files into the settings (at launch, and when one changed from outside). A file
    /// not there yet: written from the settings as they are. If settings.cson is of another
    /// format, none is read (nor written).
    static func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            otherFormat = nil
            for file in SettingField.File.files { load(file) }
            return
        }
        if let file = CSON.object(from: text) as? [String: Any], !file.isEmpty, formatVersion(file) != version {
            otherFormat = formatVersion(file) ?? 1
            return
        }
        otherFormat = nil
        for file in SettingField.File.files { load(file) }
    }

    /// Reads one file into the settings it holds.
    private static func load(_ target: SettingField.File) {
        guard let text = try? String(contentsOf: fileURL(for: target), encoding: .utf8) else {
            write(target)
            return
        }
        guard let file = CSON.object(from: text) as? [String: Any] else { return } // broken: left as it is
        guard file.isEmpty || formatVersion(file) == version else { return }
        lastWritten[target] = text
        applying = true
        defer { applying = false }
        let values = flat(file, in: target)
        // what the file no longer has: back to its default
        for key in ownValues().keys where Self.file(of: key) == target && values[key] == nil { defaults.removeObject(forKey: key) }
        for (key, value) in values where isOwn(key) { defaults.set(value, forKey: key) }
    }

    /// The values listed in `jsonData` / `base64Data` turned back into data (and the lists
    /// removed).
    private static func restoreData(_ values: inout [String: Any]) {
        let jsonPaths = (values[jsonDataKey] as? [[String]]) ?? []
        let base64Paths = (values[base64DataKey] as? [[String]]) ?? []
        values[jsonDataKey] = nil
        values[base64DataKey] = nil
        for path in jsonPaths { restore(&values, path: path) { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) } }
        for path in base64Paths { restore(&values, path: path) { ($0 as? String).flatMap { Data(base64Encoded: $0) } } }
    }

    /// The value at `path` turned back into data.
    private static func restore(_ values: inout [String: Any], path: [String], _ convert: (Any) -> Data?) {
        guard let first = path.first, let value = values[first] else { return }
        if path.count == 1 {
            if let data = convert(value) { values[first] = data }
            return
        }
        guard var nested = value as? [String: Any] else { return }
        restore(&nested, path: Array(path.dropFirst()), convert)
        values[first] = nested
    }

    // MARK: Writing

    /// A value as the file holds it; data noted with its path.
    private static func plain(_ value: Any, path: [String], json: inout [[String]], base64: inout [[String]]) -> Any? {
        switch value {
        case let data as Data:
            if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                json.append(path)
                return object
            }
            base64.append(path)
            return data.base64EncodedString()
        case let dictionary as [String: Any]:
            var out: [String: Any] = [:]
            for (key, nested) in dictionary {
                out[key] = plain(nested, path: path + [key], json: &json, base64: &base64)
            }
            return out
        case let array as [Any]:
            return array.compactMap { plain($0, path: path, json: &json, base64: &base64) }
        case is Date:
            return nil // nothing of MasterChain's; macOS's bookkeeping
        default:
            return JSONSerialization.isValidJSONObject([value]) ? value : nil
        }
    }

    /// Undeclared values as the file holds them: data as itself, its places listed.
    private static func fileValues(_ own: [String: Any]) -> [String: Any] {
        var json: [[String]] = []
        var base64: [[String]] = []
        var values: [String: Any] = [:]
        for (key, value) in own {
            values[key] = plain(value, path: [key], json: &json, base64: &base64)
        }
        if !json.isEmpty { values[jsonDataKey] = json.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") } }
        if !base64.isEmpty { values[base64DataKey] = base64.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") } }
        return values
    }

    /// Writes the settings into their files (only what changed; comments and layout stay). Not
    /// while settings.cson is of another format.
    static func write() {
        for file in SettingField.File.files { write(file) }
    }

    private static func write(_ target: SettingField.File) {
        guard otherFormat == nil, !stopped else { return }
        let values = grouped(ownValues(), in: target)
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return }
        let location = fileURL(for: target)
        let original = try? String(contentsOf: location, encoding: .utf8)
        guard let text = try? CSON.text(json: String(decoding: data, as: UTF8.self), updating: original),
              text != original else { return }
        try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
        try? text.write(to: location, atomically: true, encoding: .utf8)
        lastWritten[target] = text
        watch(target)
    }

    /// How to run the converter that comes with the app (for the note).
    private static var converterCommand: String {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/masterchain-convert").path
        return "\"\(tool)\" mac-settings"
    }

    /// Says that the file is of another format and how to convert it (once, at launch).
    private static func tellOtherFormat() {
        guard let otherFormat else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "settings.cson is of another format")
        alert.informativeText = otherFormat < version
            ? String(localized: "It is from an earlier MasterChain. Until it is converted, MasterChain neither reads nor changes it, and your changes aren't saved into it. Quit MasterChain and run in Terminal:\n\n\(converterCommand)\n\nIt converts the files and your scenes, keeping copies of the old ones.")
            : String(localized: "It is from a newer MasterChain. MasterChain neither reads nor changes it, and your changes aren't saved into it.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Show in Finder"))
        if otherFormat < version { alert.addButton(withTitle: String(localized: "Copy the command")) }
        NSApp.activate()
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .alertThirdButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(converterCommand, forType: .string)
        default:
            break
        }
    }

    // MARK: Following changes

    /// Reads the file now, then keeps it written after changes and read when changed from
    /// outside. Call once, first thing at launch.
    static func start() {
        load()
        if otherFormat != nil { DispatchQueue.main.async { MainActor.assumeIsolated { tellOtherFormat() } } }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard !applying else { return }
                onChange?()
                if terminating {
                    write()
                    return
                }
                // a moment after the last change (not at every step of a drag)
                pending?.cancel()
                let item = DispatchWorkItem { MainActor.assumeIsolated { write() } }
                pending = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
            }
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                terminating = true
                flush()
                write()
            }
        }
        watch()
    }

    /// From now on nothing is written or read (until the next launch): the files were replaced
    /// as a whole (a backup restored) and MasterChain restarts with them.
    static func stopWriting() {
        stopped = true
        pending?.cancel()
        pending = nil
        for watcher in watchers.values { watcher.cancel() }
        watchers = [:]
    }
    private static var stopped = false
    /// Called on every change of the working copy (current.mcscene follows it).
    static var onChange: (() -> Void)?

    /// Writes what is pending now.
    static func flush() {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        write()
    }

    /// Watches the files: a change from outside (an editor) is read in. Editors replace a file,
    /// so its watch starts anew on each write or rename.
    private static func watch() {
        for file in SettingField.File.files { watch(file) }
    }

    private static func watch(_ target: SettingField.File) {
        watchers[target]?.cancel()
        let location = fileURL(for: target)
        let fd = open(location.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOf: location, encoding: .utf8) else {
                    // replaced: watch the new file once it is there
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { watch(target) } }
                    return
                }
                if text != lastWritten[target] {
                    // settings.cson decides the format of all three
                    if target == .settings { load() } else if otherFormat == nil { load(target) }
                }
                if source.data.contains(.rename) || source.data.contains(.delete) { watch(target) }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watchers[target] = source
    }
}
