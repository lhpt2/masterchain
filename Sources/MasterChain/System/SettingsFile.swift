import AppKit
import Foundation
import MasterChainCore

/// MasterChain's settings and state as a CSON file people can read and edit:
/// ~/Library/Application Support/MasterChain/settings.cson (as Linux has its `settings.cson`).
///
/// The file is what counts: it is read at launch (before anything reads a setting), written a
/// moment after every change – updated in place, so comments and layout written by hand stay –
/// and read again when it is changed from outside. UserDefaults stays as the app's working copy
/// (what its views and settings bind to); macOS's own keys there aren't MasterChain's and stay out.
///
/// Values the app keeps as JSON data (chains, mixes, rules …) are in the file as themselves, not
/// as data; `jsonData` lists where they are so they go back as data. Other data (rare) is base64,
/// listed in `base64Data`.
@MainActor
enum SettingsFile {
    static var url: URL { AppFolders.base.appendingPathComponent("settings.cson") }

    private static let defaults = UserDefaults.standard
    private static var lastWritten = ""
    private static var applying = false
    private static var observer: NSObjectProtocol?
    private static var watcher: DispatchSourceFileSystemObject?
    private static var pending: DispatchWorkItem?
    /// Quitting: changes are written at once (what is saved at quit gets into the file).
    private static var terminating = false
    private static var quitObserver: NSObjectProtocol?

    /// Keys of macOS and its frameworks, not MasterChain's.
    private static func isOwn(_ key: String) -> Bool {
        !["NS", "Apple", "com.apple", "AK", "WebKit", "MSApp", "_", "NavPanel", "PKSecure"].contains { key.hasPrefix($0) }
            && key != jsonDataKey && key != base64DataKey
    }

    private static let jsonDataKey = "jsonData"
    private static let base64DataKey = "base64Data"

    // MARK: Reading

    /// MasterChain's own values in UserDefaults (as saved, without registered defaults).
    private static func ownValues() -> [String: Any] {
        let all = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? defaults.dictionaryRepresentation()
        return all.filter { isOwn($0.key) }
    }

    /// Reads the file into the settings (at launch, and when it changed from outside). No file
    /// yet: written from the settings as they are.
    static func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            write()
            return
        }
        guard let file = CSON.object(from: text) as? [String: Any] else { return } // broken: left as it is
        lastWritten = text
        applying = true
        defer { applying = false }
        let jsonPaths = (file[jsonDataKey] as? [[String]]) ?? []
        let base64Paths = (file[base64DataKey] as? [[String]]) ?? []
        var values = file
        values[jsonDataKey] = nil
        values[base64DataKey] = nil
        for path in jsonPaths { restore(&values, path: path) { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) } }
        for path in base64Paths { restore(&values, path: path) { ($0 as? String).flatMap { Data(base64Encoded: $0) } } }
        // what the file no longer has: back to its default
        for key in ownValues().keys where values[key] == nil { defaults.removeObject(forKey: key) }
        for (key, value) in values where isOwn(key) {
            if value is NSNull { defaults.removeObject(forKey: key) } else { defaults.set(value, forKey: key) }
        }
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

    /// Writes the settings into the file (only what changed; comments and layout stay).
    static func write() {
        var json: [[String]] = []
        var base64: [[String]] = []
        var values: [String: Any] = [:]
        for (key, value) in ownValues() {
            values[key] = plain(value, path: [key], json: &json, base64: &base64)
        }
        if !json.isEmpty { values[jsonDataKey] = json.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") } }
        if !base64.isEmpty { values[base64DataKey] = base64.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") } }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return }
        let original = try? String(contentsOf: url, encoding: .utf8)
        guard let text = try? CSON.text(json: String(decoding: data, as: UTF8.self), updating: original),
              text != original else { return }
        try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        lastWritten = text
        watch()
    }

    // MARK: Following changes

    /// Reads the file now, then keeps it written after changes and read when changed from
    /// outside. Call once, first thing at launch.
    static func start() {
        load()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard !applying else { return }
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

    /// Writes what is pending now.
    static func flush() {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        write()
    }

    /// Watches the file: a change from outside (an editor) is read in. Editors replace the file,
    /// so the watch starts anew on each write or rename.
    private static func watch() {
        watcher?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                    // replaced: watch the new file once it is there
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { watch() } }
                    return
                }
                if text != lastWritten { load() }
                if source.data.contains(.rename) || source.data.contains(.delete) { watch() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
