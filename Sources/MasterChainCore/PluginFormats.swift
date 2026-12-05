import Foundation
import MasterChainRust

/// The same plugin in another format (Audio Unit ↔ CLAP): recognizing it, and carrying its
/// settings over – there is no standard for either, so this is best effort. The rules are the
/// Rust foundation's (`masterchain_core::plugin_formats`, the same for every system); this wraps
/// them:
/// - The same plugin: same name and vendor, compared without case, spaces and punctuation
///   (a CLAP ID like "com.tokyodawn.kotelnikov" counts as naming the vendor too).
/// - Its whole state: plugins made with JUCE keep the same bytes in both formats (the AU state's
///   `jucePluginState` entry, a CLAP state as it is); other plugins' states don't carry over.
/// - Parameters (when the state doesn't): by name, as a share of each format's range.
public enum PluginFormats {
    /// The key JUCE's Audio Unit wrapper keeps the plugin's own state under.
    public static let juceStateKey = "jucePluginState"

    /// Whether two plugins are the same one: the same name, and the vendors agree (or one of them
    /// isn't known, e.g. a CLAP effect that isn't installed – then its ID must name the vendor).
    public static func isSamePlugin(name: String, vendor: String, clapName: String, clapVendor: String?, clapID: String) -> Bool {
        mc_plugin_is_same(name, vendor, clapName, clapVendor, clapID)
    }

    /// The plugin's own state inside an Audio Unit's state (a property list) – for a CLAP effect
    /// of the same plugin. Nil if it has none (not a JUCE plugin).
    public static func clapState(fromAudioUnitState data: Data) -> Data? {
        rustString(mc_plugin_clap_state_from_au(data.base64EncodedString())).flatMap { Data(base64Encoded: $0) }
    }

    /// An Audio Unit state (a property list, as `AUAudioUnit.fullState` takes it) for this
    /// component, holding a CLAP effect's state the way JUCE's AU wrapper reads it.
    public static func audioUnitState(fromCLAPState state: Data, type: UInt32, subtype: UInt32, manufacturer: UInt32,
                                      name: String) -> Data?
    {
        rustString(mc_plugin_au_state_from_clap(state.base64EncodedString(), type, subtype, manufacturer, name))
            .flatMap { Data(base64Encoded: $0) }
    }

    /// A parameter for carrying values over by name.
    public struct Parameter: Equatable, Sendable, Codable {
        public var name: String
        public var min: Double
        public var max: Double
        public var value: Double

        public init(name: String, min: Double, max: Double, value: Double) {
            self.name = name
            self.min = min
            self.max = max
            self.value = value
        }
    }

    /// The values for `target`'s parameters (by its index) from `source`'s of the same name: the
    /// same share of each one's range. Parameters without a match are left out.
    public static func transfer(from source: [Parameter], to target: [Parameter]) -> [Int: Double] {
        let encoder = JSONEncoder()
        guard let from = try? encoder.encode(source), let to = try? encoder.encode(target),
              let json = rustString(mc_plugin_transfer(String(decoding: from, as: UTF8.self), String(decoding: to, as: UTF8.self))),
              let values = try? JSONDecoder().decode([String: Double].self, from: Data(json.utf8)) else { return [:] }
        return Dictionary(uniqueKeysWithValues: values.compactMap { key, value in Int(key).map { ($0, value) } })
    }
}
