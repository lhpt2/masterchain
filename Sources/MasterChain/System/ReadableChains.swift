import CryptoKit
import Foundation
import MasterChainCore

/// Effect chains as MasterChain's files hold them (current.mcscene, scenes): readable where they
/// can be, with what can't be read in files of its own.
///
/// - A JSFX's sliders are a list of `{ slider: 3, name: "Threshold (dB)", value: -12 }` (the
///   name from the plugin's file, for reading; `slider` or, without it, `name` says which).
///   They count over the plugin's own saved data: change a value in the file, and it is used.
/// - An Audio Unit's parameters that differ from its defaults are a list of
///   `{ id: "gain", name: "Gain", value: -3 }` beside its state, and count over it too.
/// - A CLAP effect's values are a list of `{ id: 7, name: "Drive", value: 0.25 }` (names of
///   plugins loaded in this session).
/// - What plugins keep as opaque data – an Audio Unit's state, a JSFX's `@serialize` data – is a
///   file in `plugin-states` (`plugin-states/Luftikus-3f9a2c41.aupreset`, an Audio Unit preset
///   as macOS has them: a property list), named by its content, so equal states are one file.
///
/// Works on the JSON the app's types encode to (`EffectSlot`, `ChainPreset.Slot`, wherever they
/// are), so it serves every file with chains in it.
enum ReadableChains {
    static let folderName = "plugin-states"
    /// Where an Audio Unit's saved state notes its changed parameters (`[{id, name, value}]`;
    /// not the unit's own key – taken out before the state is given to it).
    static let auParamsKey = "MasterChainParams"
    static var folder: URL { AppFolders.base.appendingPathComponent(folderName, isDirectory: true) }

    // MARK: Into the file

    /// A JSON value (as decoded) with its chains readable, the states written to their files.
    static func forFile(_ value: Any) -> Any {
        switch value {
        case let array as [Any]:
            return array.map(forFile)
        case var object as [String: Any]:
            for (key, nested) in object {
                switch key {
                case "jsfx":
                    object[key] = readableJSFX(nested)
                case "audioUnit":
                    object[key] = withStateFile(nested, name: auName(nested), ext: "aupreset")
                case "clap":
                    object[key] = readableCLAP(nested)
                case "jsfxData":
                    if let base64 = nested as? String { object[key] = stateFile(base64: base64, name: "JSFX", ext: "jsfxdata") ?? base64 }
                default:
                    object[key] = forFile(nested)
                }
            }
            return object
        default:
            return value
        }
    }

    /// A JSFX's path and sliders, the sliders as a list with their names.
    private static func readableJSFX(_ value: Any) -> Any {
        guard var jsfx = value as? [String: Any], let path = jsfx["path"] as? String,
              let flat = jsfx["sliders"] as? [Any] else { return value }
        let names = sliderNames(path)
        var params: [[String: Any]] = []
        var index = 0
        // `[Int: Double]` is encoded as [key, value, key, value …]
        while index + 1 < flat.count {
            if let slider = (flat[index] as? NSNumber)?.intValue, let number = flat[index + 1] as? NSNumber {
                var param: [String: Any] = ["slider": slider, "value": number]
                if let name = names[slider] { param["name"] = name }
                params.append(param)
            }
            index += 2
        }
        params.sort { ($0["slider"] as? Int ?? 0) < ($1["slider"] as? Int ?? 0) }
        jsfx["sliders"] = nil
        jsfx["params"] = params
        return jsfx
    }

    private static func auName(_ value: Any) -> String {
        ((value as? [String: Any])?["_0"] as? [String: Any])?["name"] as? String ?? "Audio Unit"
    }

    /// An Audio Unit's case with its `state` as a file and its changed parameters readable
    /// beside it (`params: [{ id, name, value }]`, see `auParamsKey`).
    private static func withStateFile(_ value: Any, name: String, ext: String) -> Any {
        guard var unit = value as? [String: Any], let base64 = unit["state"] as? String,
              let data = Data(base64Encoded: base64) else { return value }
        var stateData = data
        if var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let params = plist.removeValue(forKey: auParamsKey) as? [[String: Any]] {
            unit["params"] = params
            stateData = (try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)) ?? data
        }
        if let file = stateFile(base64: stateData.base64EncodedString(), name: name, ext: ext) { unit["state"] = file }
        return unit
    }

    /// An Audio Unit's state from its file, with the parameters of the file's `params` (which
    /// count over the state when it is applied).
    private static func appAudioUnit(_ value: Any) -> Any {
        guard var unit = value as? [String: Any] else { return value }
        var data: Data?
        if let file = unit["state"] as? String, file.hasPrefix(folderName + "/") {
            data = try? Data(contentsOf: AppFolders.base.appendingPathComponent(file))
        } else if let base64 = unit["state"] as? String {
            data = Data(base64Encoded: base64)
        }
        if let params = unit.removeValue(forKey: "params") as? [[String: Any]], !params.isEmpty {
            var plist = data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
            plist[auParamsKey] = params
            data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        }
        unit["state"] = data?.base64EncodedString() ?? NSNull()
        return unit
    }

    /// Writes a state into `plugin-states` (an Audio Unit's as an XML property list, readable);
    /// its path there.
    private static func stateFile(base64: String, name: String, ext: String) -> String? {
        guard var data = Data(base64Encoded: base64) else { return nil }
        if ext == "aupreset", let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            data = xml
        }
        let hash = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        let fileName = safeFileName("\(name)-\(hash)", fallback: hash, extension: ext)
        let url = folder.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        }
        return folderName + "/" + fileName
    }

    // MARK: From the file

    /// A JSON value from a file, as the app's types decode it: sliders by number, states as data.
    static func fromFile(_ value: Any) -> Any {
        switch value {
        case let array as [Any]:
            return array.map(fromFile)
        case var object as [String: Any]:
            for (key, nested) in object {
                switch key {
                case "jsfx":
                    object[key] = appJSFX(nested)
                case "audioUnit":
                    object[key] = appAudioUnit(nested)
                case "clap":
                    object[key] = appCLAP(nested)
                case "jsfxData":
                    if let file = nested as? String, file.hasPrefix(folderName + "/") { object[key] = stateData(file) }
                default:
                    object[key] = fromFile(nested)
                }
            }
            return object
        default:
            return value
        }
    }

    private static func appJSFX(_ value: Any) -> Any {
        guard var jsfx = value as? [String: Any], let params = jsfx["params"] as? [[String: Any]] else { return value }
        let path = jsfx["path"] as? String ?? ""
        var byName: [String: Int]?
        var flat: [Any] = []
        for param in params {
            guard let number = param["value"] as? NSNumber else { continue }
            var slider = (param["slider"] as? NSNumber)?.intValue
            if slider == nil, let name = param["name"] as? String {
                if byName == nil { byName = Dictionary(sliderNames(path).map { ($1, $0) }, uniquingKeysWith: { first, _ in first }) }
                slider = byName?[name]
            }
            if let slider { flat += [slider, number] }
        }
        jsfx["params"] = nil
        jsfx["sliders"] = flat
        return jsfx
    }

    /// A state file's content as the app's JSON has data (base64); NSNull if it is gone (the
    /// plugin then starts with its defaults).
    private static func stateData(_ file: String) -> Any {
        let url = AppFolders.base.appendingPathComponent(file)
        return (try? Data(contentsOf: url))?.base64EncodedString() ?? NSNull()
    }

    // MARK: CLAP

    /// The parameter names of the CLAP effects loaded so far, by plugin ID (`CLAPNode` notes
    /// them): so the files can name the values. Main thread only.
    nonisolated(unsafe) static var clapParamNames: [String: [Int: String]] = [:]

    /// A CLAP effect (`{id, name, params: {"7": 0.25}, state}`) with its values as a list with
    /// their names and its state as a file.
    private static func readableCLAP(_ value: Any) -> Any {
        guard var clap = value as? [String: Any] else { return value }
        let names = (clap["id"] as? String).flatMap { clapParamNames[$0] } ?? [:]
        if let values = clap["params"] as? [String: Any] {
            clap["params"] = values.compactMap { key, value -> [String: Any]? in
                guard let id = Int(key), let number = value as? NSNumber else { return nil }
                var param: [String: Any] = ["id": id, "value": number]
                if let name = names[id] { param["name"] = name }
                return param
            }.sorted { ($0["id"] as? Int ?? 0) < ($1["id"] as? Int ?? 0) }
        }
        if let base64 = clap["state"] as? String,
           let file = stateFile(base64: base64, name: clap["name"] as? String ?? "CLAP", ext: "clapstate") {
            clap["state"] = file
        }
        return clap
    }

    private static func appCLAP(_ value: Any) -> Any {
        guard var clap = value as? [String: Any] else { return value }
        if let params = clap["params"] as? [[String: Any]] {
            let pluginID = clap["id"] as? String ?? ""
            let byName = Dictionary((clapParamNames[pluginID] ?? [:]).map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            var values: [String: Any] = [:]
            for param in params {
                guard let number = param["value"] as? NSNumber,
                      let id = (param["id"] as? NSNumber)?.intValue ?? (param["name"] as? String).flatMap({ byName[$0] }) else { continue }
                values[String(id)] = number
            }
            clap["params"] = values
        }
        if let file = clap["state"] as? String, file.hasPrefix(folderName + "/") { clap["state"] = stateData(file) }
        return clap
    }

    // MARK: JSFX slider names

    nonisolated(unsafe) private static var namesCache: [String: [Int: String]] = [:]

    /// The names of a JSFX's sliders, from its file (`slider3:-12<-60,0,1>Threshold (dB)`);
    /// empty if it isn't found.
    static func sliderNames(_ path: String) -> [Int: String] {
        if let cached = namesCache[path] { return cached }
        let folders = UserDefaults.standard.stringArray(forKey: Keys.jsfxFolders) ?? []
        let resolved = Reaper.resolveJSFX(path, in: folders)
        var names: [Int: String] = [:]
        if let text = try? String(contentsOfFile: resolved, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) {
                if let declaration = sliderDeclaration(String(line)) { names[declaration.0] = declaration.1 }
            }
        }
        namesCache[path] = names
        return names
    }

    /// A slider's number and name from its declaration line.
    static func sliderDeclaration(_ line: String) -> (Int, String)? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("slider"), let colon = line.firstIndex(of: ":"),
              let slider = Int(line[line.index(line.startIndex, offsetBy: 6)..<colon]) else { return nil }
        let rest = line[line.index(after: colon)...]
        var name: Substring
        if let close = rest.lastIndex(of: ">") {
            name = rest[rest.index(after: close)...]
        } else if let space = rest.firstIndex(of: " ") {
            name = rest[rest.index(after: space)...]
        } else {
            return nil
        }
        name = name.drop { $0 == "-" || $0 == " " } // "-" hides a slider
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : (slider, trimmed)
    }
}

extension MasterChainScene {
    /// The scene as its file holds it, chains readable (`ReadableChains`); `updating` the file
    /// as it is (its comments stay).
    func readableFileData(updating original: String? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let object = try JSONSerialization.jsonObject(with: encoder.encode(self), options: [.fragmentsAllowed])
        let json = try JSONSerialization.data(withJSONObject: ReadableChains.forFile(object), options: [.sortedKeys])
        return Data(try CSON.text(json: String(decoding: json, as: UTF8.self), updating: original).utf8)
    }

    /// A scene from its file, chains as `readableFileData` writes them.
    static func readable(_ data: Data) throws -> MasterChainScene {
        guard let object = CSON.object(from: String(decoding: data, as: UTF8.self)) else { throw CSON.Failure.notCSON }
        let json = try JSONSerialization.data(withJSONObject: ReadableChains.fromFile(object), options: [.fragmentsAllowed])
        return try JSONDecoder().decode(MasterChainScene.self, from: json)
    }
}
