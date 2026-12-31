import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

/// Effect chains as MasterChain's files hold them (current.mcscene, scenes): readable where they
/// can be, with what can't be read in files of its own – done by the Rust foundation
/// (`masterchain_core::readable`, the same for the Linux app), which describes the format: a
/// JSFX's sliders and a CLAP effect's values as lists with their names, an Audio Unit's changed
/// parameters beside its state, the plugins' opaque states as files in `plugin-states`.
///
/// Works on the JSON the app's types encode to (`EffectSlot`, `ChainPreset.Slot`, wherever they
/// are), so it serves every file with chains in it.
package enum ReadableChains {
    /// Where an Audio Unit's saved state notes its changed parameters (`[{id, name, value}]`;
    /// not the unit's own key – taken out before the state is given to it). The same as
    /// `AU_PARAMS_KEY` in the Rust foundation.
    package static let auParamsKey = "MasterChainParams"

    /// The parameter names of the CLAP effects loaded so far, by plugin ID (`CLAPNode` notes
    /// them): so the files can name the values. Main thread only.
    package nonisolated(unsafe) static var clapParamNames: [String: [Int: String]] = [:]

    /// A JSON value (as decoded) with its chains readable, the states written to their files.
    /// `base`: the folder whose `plugin-states` holds the states (MasterChain's own by default).
    package static func forFile(_ value: Any, base: URL = AppFolders.base) -> Any {
        call(value, toFile: true, base: base) ?? value
    }

    /// A JSON value from a file, as the app's types decode it: sliders and values as maps,
    /// states as data (base64).
    package static func fromFile(_ value: Any, base: URL = AppFolders.base) -> Any {
        call(value, toFile: false, base: base) ?? value
    }

    /// What the Rust side needs to name things: the JSFX folders, the CLAP effects' parameters.
    private static var names: String {
        let clap = clapParamNames.mapValues { params in Dictionary(uniqueKeysWithValues: params.map { (String($0.key), $0.value) }) }
        let object: [String: Any] = ["jsfxFolders": Stored.strings(Keys.jsfxFolders), "clap": clap]
        return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func call(_ value: Any, toFile: Bool, base url: URL) -> Any? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return nil }
        let json = String(decoding: data, as: UTF8.self)
        let base = url.path
        let result = toFile ? rustString(mc_chains_to_file(json, base, names)) : rustString(mc_chains_from_file(json, base, names))
        return result.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed]) }
    }
}

extension MasterChainScene {
    /// The scene as its file holds it, chains readable (`ReadableChains`); `updating` the file
    /// as it is (its comments stay).
    package func readableFileData(updating original: String? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let object = try JSONSerialization.jsonObject(with: encoder.encode(self), options: [.fragmentsAllowed])
        let json = try JSONSerialization.data(withJSONObject: ReadableChains.forFile(object), options: [.sortedKeys])
        return try Data(CSON.text(json: String(decoding: json, as: UTF8.self), updating: original).utf8)
    }

    /// A scene from its file, chains as `readableFileData` writes them.
    package static func readable(_ data: Data) throws -> MasterChainScene {
        guard let object = CSON.object(from: String(decoding: data, as: UTF8.self)) else { throw CSON.Failure.notCSON }
        let json = try JSONSerialization.data(withJSONObject: ReadableChains.fromFile(object), options: [.fragmentsAllowed])
        return try JSONDecoder().decode(MasterChainScene.self, from: json)
    }
}
