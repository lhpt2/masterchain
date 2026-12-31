import AppKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import UniformTypeIdentifiers

/// A whole MasterChain in one file, to bring it to another computer: the settings and state
/// files, scenes, chains, presets, plugin states – and the plugins they use, as the target
/// system can run them – packed as `.tar.xz` (LZMA; `tar -xJf` unpacks it anywhere).
///
/// In the archive:
/// - `MasterChain/` – the folder ~/Library/Application Support/MasterChain (without its backups);
/// - `Plugins/AudioUnits/` – the Audio Units used (`.component`; macOS only);
/// - `Plugins/CLAP/` – the CLAP effects used (`.clap` bundles; for a Mac – Linux needs its own
///   builds);
/// - `Plugins/JSFX/` – the JSFX used, with what they import, by their path in their folder;
/// - `backup.cson` – what it holds: the target system, where each plugin was, what is missing.
///
/// Restoring puts the folder in place (the one there is kept beside it), installs the Audio Units
/// into ~/Library/Audio/Plug-Ins/Components and the JSFX into your JSFX folder, and changes the
/// JSFX paths in the files to where they are now.
@MainActor
package enum Backup {
    package enum Target: String, Codable {
        case macOS
        case linux
    }

    /// What a backup holds, as `backup.cson` lists it.
    package struct Manifest: Codable {
        package var version = 1
        package var target: Target
        package var created: String
        package var app: String
        /// JSFX: the path it had → its path in the archive (under Plugins/JSFX).
        package var jsfx: [String: String] = [:]
        /// Audio Units: name → the bundle in the archive (under Plugins/AudioUnits).
        package var audioUnits: [String: String] = [:]
        /// CLAP effects: plugin ID → the bundle in the archive (under Plugins/CLAP).
        package var clap: [String: String] = [:]
        /// Plugins used but not in the archive, with why.
        package var missing: [String] = []
    }

    package static let fileExtension = "tar.xz"
    package static let manifestName = "backup.cson"
    private static let folderName = "MasterChain"
    /// Folders in MasterChain's folder not to pack (backups of their own).
    private static let left = ["backup-settings"]

    // MARK: What is used

    /// The plugins the files use: JSFX paths and Audio Units, from current.mcscene, the scenes
    /// and the saved chains.
    package static func usedPlugins(chainFiles: [ChainPreset]) -> (jsfx: Set<String>, audioUnits: [AUComponent], clap: [String: String]) {
        var jsfx = Set<String>()
        var units: [AUComponent] = []
        var clap: [String: String] = [:]
        func walk(_ value: Any) {
            switch value {
            case let array as [Any]:
                array.forEach(walk)
            case let object as [String: Any]:
                if let path = (object["jsfx"] as? [String: Any])?["path"] as? String {
                    jsfx.insert(path)
                }
                if let effect = object["clap"] as? [String: Any], let id = effect["id"] as? String {
                    clap[id] = effect["name"] as? String ?? id
                }
                if let component = ((object["audioUnit"] as? [String: Any])?["_0"]).flatMap(auComponent),
                   !units.contains(where: { $0.isSamePlugin(as: component) })
                {
                    units.append(component)
                }
                object.values.forEach(walk)
            default:
                break
            }
        }
        var texts: [String] = []
        if let current = try? String(contentsOf: CurrentSceneFile.url, encoding: .utf8) {
            texts.append(current)
        }
        let scenes = AppFolders.base.appendingPathComponent("scenes")
        for url in (try? FileManager.default.contentsOfDirectory(at: scenes, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension == MasterChainScene.fileExtension
        {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                texts.append(text)
            }
        }
        texts.compactMap(CSON.object(from:)).forEach(walk)
        let encoder = JSONEncoder()
        for chain in chainFiles {
            if let data = try? encoder.encode(chain), let object = try? JSONSerialization.jsonObject(with: data) {
                walk(object)
            }
        }
        return (jsfx, units, clap)
    }

    private static func auComponent(_ value: Any) -> AUComponent? {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(AUComponent.self, from: data)
    }

    // MARK: Packing

    /// Packs everything into `destination` for `target`. Returns the manifest.
    package static func create(at destination: URL, target: Target, jsfxFolders: [String], chainFiles: [ChainPreset]) throws -> Manifest {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("MasterChain-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        // MasterChain's folder, as it is now
        SettingsFile.flush()
        SettingsFile.write()
        CurrentSceneFile.model?.writeCurrentScene()
        let folder = staging.appendingPathComponent(folderName, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in try fm.contentsOfDirectory(at: AppFolders.base, includingPropertiesForKeys: nil)
            where !left.contains(item.lastPathComponent) && !item.lastPathComponent.hasPrefix(".")
        {
            try fm.copyItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
        }

        let formatter = ISO8601DateFormatter()
        var manifest = Manifest(target: target, created: formatter.string(from: Date()),
                                app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        let used = usedPlugins(chainFiles: chainFiles)

        // JSFX: every system runs them
        let jsfxRoot = staging.appendingPathComponent("Plugins/JSFX", isDirectory: true)
        for path in used.jsfx.sorted() {
            let resolved = Reaper.resolveJSFX(path, in: jsfxFolders)
            guard fm.fileExists(atPath: resolved) else {
                manifest.missing.append("JSFX \(path): not found")
                continue
            }
            let relative = relativePath(resolved, in: jsfxFolders)
            for (source, inArchive) in withImports(resolved, relative: relative, folders: jsfxFolders) {
                let target = jsfxRoot.appendingPathComponent(inArchive)
                guard !fm.fileExists(atPath: target.path) else { continue }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: URL(fileURLWithPath: source), to: target)
            }
            manifest.jsfx[path] = relative
        }

        // Audio Units: only for a Mac, only those that are bundles of their own (AUv3 come with
        // their app)
        let unitsRoot = staging.appendingPathComponent("Plugins/AudioUnits", isDirectory: true)
        for unit in used.audioUnits {
            let name = "\(unit.manufacturerName): \(unit.name)"
            guard target == .macOS else {
                manifest.missing.append("Audio Unit \(name): runs on macOS only")
                continue
            }
            guard let bundle = componentBundle(of: unit) else {
                manifest.missing.append("Audio Unit \(name): part of an app (AUv3) or not installed – install it on the other Mac")
                continue
            }
            let target = unitsRoot.appendingPathComponent(bundle.lastPathComponent)
            if !fm.fileExists(atPath: target.path) {
                try fm.createDirectory(at: unitsRoot, withIntermediateDirectories: true)
                try fm.copyItem(at: bundle, to: target)
            }
            manifest.audioUnits[name] = bundle.lastPathComponent
        }
        // CLAP effects: bundles built for the system they were installed on
        let clapRoot = staging.appendingPathComponent("Plugins/CLAP", isDirectory: true)
        for (id, name) in used.clap.sorted(by: { $0.value < $1.value }) {
            guard target == .macOS else {
                manifest.missing.append("CLAP \(name): install its Linux build there (a Mac's .clap doesn't run on Linux)")
                continue
            }
            #if CLAP
                guard let path = CLAPHost.installed().first(where: { $0.id == id })?.path else {
                    manifest.missing.append("CLAP \(name): not installed")
                    continue
                }
                let bundle = URL(fileURLWithPath: path)
                let target = clapRoot.appendingPathComponent(bundle.lastPathComponent)
                if !fm.fileExists(atPath: target.path) {
                    try fm.createDirectory(at: clapRoot, withIntermediateDirectories: true)
                    try fm.copyItem(at: bundle, to: target)
                }
                manifest.clap[id] = bundle.lastPathComponent
            #else
                manifest.missing.append("CLAP \(name): this edition of MasterChain doesn't run CLAP effects")
            #endif
        }
        if target == .linux {
            manifest.missing.append("MasterChain for Linux reads the scenes, chains, presets and JSFX; its settings are its own (settings.cson there)")
        }

        try Data(CSON.text(manifest).utf8).write(to: staging.appendingPathComponent(manifestName))
        try? fm.removeItem(at: destination)
        try run("/usr/bin/tar", ["-cJf", destination.path, "-C", staging.path, "."])
        return manifest
    }

    /// The `.component` bundle of an Audio Unit (AUv2), found by its component codes in the bundles'
    /// Info.plist – in the usual folders and the ones added in the settings. Nil for one that
    /// comes with an app (AUv3) or isn't installed.
    private static func componentBundle(of unit: AUComponent) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Audio/Plug-Ins/Components").path
        let folders = [home, "/Library/Audio/Plug-Ins/Components"] + Stored.strings(Keys.auFolders)
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".component") {
                let bundle = URL(fileURLWithPath: folder).appendingPathComponent(name)
                guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
                      let components = info["AudioComponents"] as? [[String: Any]] else { continue }
                if components.contains(where: { matches($0, unit) }) {
                    return bundle
                }
            }
        }
        return nil
    }

    /// Whether an entry of a bundle's `AudioComponents` is this component (its codes are four
    /// characters each).
    private static func matches(_ entry: [String: Any], _ unit: AUComponent) -> Bool {
        func code(_ key: String) -> UInt32? {
            guard let text = entry[key] as? String, text.utf8.count == 4 else { return nil }
            return text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
        }
        return code("type") == unit.type && code("subtype") == unit.subtype && code("manufacturer") == unit.manufacturer
    }

    /// A JSFX's path relative to the JSFX folder it is in (else its file name).
    private static func relativePath(_ path: String, in folders: [String]) -> String {
        for folder in folders {
            let root = (folder as NSString).standardizingPath + "/"
            if path.hasPrefix(root) {
                return String(path.dropFirst(root.count))
            }
        }
        return (path as NSString).lastPathComponent
    }

    /// A JSFX and the files it imports (`import name.jsfx-inc`, beside it or in a JSFX folder),
    /// each with its path in the archive.
    private static func withImports(_ path: String, relative: String, folders: [String]) -> [(String, String)] {
        var result: [(String, String)] = []
        var seen = Set<String>()
        var queue = [(path, relative)]
        while let next = queue.popLast() {
            let (file, inArchive) = next
            guard seen.insert(file).inserted else { continue }
            result.append((file, inArchive))
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("import ") else { continue }
                let name = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
                let besides = ((file as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
                let candidates = [besides] + folders.map { ($0 as NSString).appendingPathComponent(name) }
                if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    queue.append((found, relativePath(found, in: folders)))
                }
            }
        }
        return result
    }

    // MARK: Restoring

    /// Unpacks a backup and puts it in place. Returns the manifest and notes for the person.
    package static func restore(from archive: URL, jsfxFolder: URL) throws -> (manifest: Manifest, notes: [String]) {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("MasterChain-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try run("/usr/bin/tar", ["-xJf", archive.path, "-C", staging.path])
        let manifest = try CSON.decode(Manifest.self, from: Data(contentsOf: staging.appendingPathComponent(manifestName)))
        var notes = manifest.missing

        // Audio Units into the user's components folder (installed ones stay)
        let components = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Audio/Plug-Ins/Components", isDirectory: true)
        let units = staging.appendingPathComponent("Plugins/AudioUnits", isDirectory: true)
        for bundle in (try? fm.contentsOfDirectory(at: units, includingPropertiesForKeys: nil)) ?? [] {
            let target = components.appendingPathComponent(bundle.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                continue
            }
            try fm.createDirectory(at: components, withIntermediateDirectories: true)
            try fm.copyItem(at: bundle, to: target)
            // copied from another Mac: not quarantined, so macOS loads it
            try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])
        }

        // CLAP effects into the user's CLAP folder (installed ones stay)
        let clapFolder = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Audio/Plug-Ins/CLAP", isDirectory: true)
        // (only a Mac's: a Linux backup's are Linux builds)
        let claps = staging.appendingPathComponent("Plugins/CLAP", isDirectory: true)
        let macCLAPs = manifest.target == .macOS ? (try? fm.contentsOfDirectory(at: claps, includingPropertiesForKeys: nil)) ?? [] : []
        if manifest.target == .linux, !manifest.clap.isEmpty {
            notes.append(String(localized: "Its CLAP effects are Linux builds: install their Mac builds here."))
        }
        for bundle in macCLAPs {
            let target = clapFolder.appendingPathComponent(bundle.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                continue
            }
            try fm.createDirectory(at: clapFolder, withIntermediateDirectories: true)
            try fm.copyItem(at: bundle, to: target)
            try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])
        }

        // JSFX into the JSFX folder; the files' paths changed to where they are now
        var replacements: [String: String] = [:]
        let jsfxSource = staging.appendingPathComponent("Plugins/JSFX", isDirectory: true)
        if let files = fm.enumerator(at: jsfxSource, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let relative = String(file.path.dropFirst(jsfxSource.path.count + 1))
                let target = jsfxFolder.appendingPathComponent(relative)
                if fm.fileExists(atPath: target.path) {
                    continue
                }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: file, to: target)
            }
        }
        for (old, relative) in manifest.jsfx where old.hasPrefix("/") {
            replacements[old] = jsfxFolder.appendingPathComponent(relative).path
        }

        // MasterChain's folder: the one there kept beside it
        let restored = staging.appendingPathComponent(folderName, isDirectory: true)
        rewritePaths(in: restored, replacements)
        if fm.fileExists(atPath: AppFolders.base.path) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let kept = AppFolders.base.deletingLastPathComponent().appendingPathComponent("MasterChain before restore \(stamp)")
            try fm.moveItem(at: AppFolders.base, to: kept)
            notes.append(String(localized: "Your MasterChain folder as it was is kept as “\(kept.lastPathComponent)”."))
        }
        try fm.moveItem(at: restored, to: AppFolders.base)
        return (manifest, notes)
    }

    /// Changes the JSFX paths in the CSON files (settings, current state, scenes).
    private static func rewritePaths(in folder: URL, _ replacements: [String: String]) {
        guard !replacements.isEmpty, let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in files where ["cson", MasterChainScene.fileExtension].contains(file.pathExtension) {
            guard var text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let before = text
            for (old, new) in replacements {
                text = text.replacingOccurrences(of: "\"\(old)\"", with: "\"\(new)\"")
            }
            if text != before {
                try? text.write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "\(tool): \(message)"])
        }
    }
}

extension RouterModel {
    /// Asks for the target system and where to save, then packs everything (see `Backup`).
    package func createBackup() {
        let ask = NSAlert()
        ask.messageText = String(localized: "Back up MasterChain")
        ask.informativeText = String(localized: "Settings, the current state, scenes, chains, presets and the plugins they use, in one file. For which system? A Mac gets the Audio Units and CLAP effects too; for Linux the JSFX (CLAP effects need their Linux builds there).")
        ask.addButton(withTitle: String(localized: "macOS"))
        ask.addButton(withTitle: String(localized: "Linux"))
        ask.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        let answer = ask.runModal()
        guard answer != .alertThirdButtonReturn else { return }
        let target: Backup.Target = answer == .alertFirstButtonReturn ? .macOS : .linux

        let panel = NSSavePanel()
        panel.title = String(localized: "Save the backup")
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "MasterChain backup \(day) (\(target.rawValue)).\(Backup.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        captureAudioUnitStates()
        captureJSFXStates()
        let chains = savedChains().compactMap { try? readChainFile($0.url).preset }
        do {
            let manifest = try Backup.create(at: url, target: target, jsfxFolders: jsfxFolders, chainFiles: chains)
            let done = NSAlert()
            done.messageText = String(localized: "Backup saved")
            var lines = [String(localized: "\(manifest.audioUnits.count) Audio Unit(s), \(manifest.clap.count) CLAP effect(s), \(manifest.jsfx.count) JSFX.")]
            if !manifest.missing.isEmpty {
                lines.append(String(localized: "Not in it:") + "\n• " + manifest.missing.joined(separator: "\n• "))
            }
            done.informativeText = lines.joined(separator: "\n\n")
            done.runModal()
        } catch {
            audioState.errorMessage = String(localized: "The backup could not be saved: \(error.localizedDescription)")
        }
    }

    /// Restores a backup (asks first), then restarts MasterChain with it.
    package func restoreBackup() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Restore a MasterChain backup")
        panel.allowedContentTypes = [UTType(filenameExtension: "xz")].compactMap(\.self)
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let confirm = NSAlert()
        confirm.messageText = String(localized: "Restore “\(url.lastPathComponent)”?")
        confirm.informativeText = String(localized: "Its settings, state, scenes, chains and presets replace yours (yours are kept in a folder beside them). Its Audio Units go into ~/Library/Audio/Plug-Ins/Components, its CLAP effects into ~/Library/Audio/Plug-Ins/CLAP, its JSFX into your JSFX folder; plugins you have stay. MasterChain restarts then.")
        confirm.addButton(withTitle: String(localized: "Restore"))
        confirm.addButton(withTitle: String(localized: "Cancel"))
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        let jsfxFolder = jsfxFolders.first.map { URL(fileURLWithPath: $0) }
            ?? Reaper.folder("Effects")
            ?? AppFolders.base.appendingPathComponent("JSFX", isDirectory: true)
        captureAudioUnitStates()
        SettingsFile.flush()
        do {
            let result = try Backup.restore(from: url, jsfxFolder: jsfxFolder)
            if !jsfxFolders.contains(jsfxFolder.path) {
                // the restored settings decide the folders; make sure this one is among them
                notePendingJSFXFolder(jsfxFolder.path)
            }
            let done = NSAlert()
            done.messageText = String(localized: "Backup restored – MasterChain restarts")
            done.informativeText = result.notes.isEmpty ? "" : "• " + result.notes.joined(separator: "\n• ")
            done.runModal()
            // what the files now say, not what this run still holds
            SettingsFile.stopWriting()
            CurrentSceneFile.stop()
            relaunch()
        } catch {
            audioState.errorMessage = String(localized: "The backup could not be restored: \(error.localizedDescription)")
        }
    }

    /// A JSFX folder the restored files' JSFX are in, added to the restored settings.
    private func notePendingJSFXFolder(_ folder: String) {
        let url = SettingsFile.fileURL(for: .settings)
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              var settings = CSON.object(from: text) as? [String: Any] else { return }
        var effects = settings["effects"] as? [String: Any] ?? [:]
        var folders = effects["jsfx_folders"] as? [String] ?? []
        guard !folders.contains(folder) else { return }
        folders.append(folder)
        effects["jsfx_folders"] = folders
        settings["effects"] = effects
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]),
              let new = try? CSON.text(json: String(decoding: data, as: UTF8.self), updating: text) else { return }
        try? new.write(to: url, atomically: true, encoding: .utf8)
    }
}
