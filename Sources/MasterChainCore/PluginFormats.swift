import Foundation

/// The same plugin in another format (Audio Unit ↔ CLAP): recognizing it, and carrying its
/// settings over – there is no standard for either, so this is best effort:
/// - The same plugin: same name and vendor, compared without case, spaces and punctuation
///   (a CLAP ID like "com.tokyodawn.kotelnikov" counts as naming the vendor too).
/// - Its whole state: plugins made with JUCE keep the same bytes in both formats (the AU state's
///   `jucePluginState` entry, a CLAP state as it is); other plugins' states don't carry over.
/// - Parameters (when the state doesn't): by name, as a share of each format's range.
public enum PluginFormats {
    /// The key JUCE's Audio Unit wrapper keeps the plugin's own state under.
    public static let juceStateKey = "jucePluginState"

    /// A name or vendor reduced to letters and digits, lowercased ("TDR Kotelnikov" → "tdrkotelnikov").
    public static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Whether two plugins are the same one: the same name, and the vendors agree (or one of them
    /// isn't known, e.g. a CLAP effect that isn't installed – then its ID must name the vendor).
    public static func isSamePlugin(name: String, vendor: String, clapName: String, clapVendor: String?, clapID: String) -> Bool {
        let a = normalized(name)
        guard !a.isEmpty, a == normalized(clapName) || a == normalized(strippingVendor(clapName, vendor: vendor)) else { return false }
        let v = normalized(vendor)
        if let clapVendor, !normalized(clapVendor).isEmpty {
            let w = normalized(clapVendor)
            return v.isEmpty || v == w || v.contains(w) || w.contains(v)
        }
        let id = normalized(clapID)
        return v.isEmpty || id.contains(v) || vendorWords(vendor).contains { id.contains($0) }
    }

    /// "TDR Kotelnikov" with vendor "Tokyo Dawn Labs" stays; "Vendor Plugin" with vendor
    /// "Vendor" becomes "Plugin" (some formats put the vendor in the name).
    private static func strippingVendor(_ name: String, vendor: String) -> String {
        let trimmed = vendor.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, name.lowercased().hasPrefix(trimmed.lowercased()) else { return name }
        return String(name.dropFirst(trimmed.count))
    }

    /// A vendor's words of 4 letters or more ("Tokyo Dawn Labs" → tokyo, dawn, labs).
    private static func vendorWords(_ vendor: String) -> [String] {
        vendor.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { normalized(String($0)) }.filter { $0.count >= 4 }
    }

    /// The plugin's own state inside an Audio Unit's state (a property list) – for a CLAP effect
    /// of the same plugin. Nil if it has none (not a JUCE plugin).
    public static func clapState(fromAudioUnitState data: Data) -> Data? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let state = plist[juceStateKey] as? Data, !state.isEmpty else { return nil }
        return state
    }

    /// An Audio Unit state (a property list, as `AUAudioUnit.fullState` takes it) for this
    /// component, holding a CLAP effect's state the way JUCE's AU wrapper reads it.
    public static func audioUnitState(fromCLAPState state: Data, type: UInt32, subtype: UInt32, manufacturer: UInt32,
                                      name: String) -> Data? {
        guard !state.isEmpty else { return nil }
        // The AU preset keys (version 0 and the component's codes must match, or the unit
        // refuses the state), plus JUCE's own entry.
        let plist: [String: Any] = [
            "version": 0,
            "type": Int(Int32(bitPattern: type)),
            "subtype": Int(Int32(bitPattern: subtype)),
            "manufacturer": Int(Int32(bitPattern: manufacturer)),
            "name": name,
            juceStateKey: state,
        ]
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    /// A parameter for carrying values over by name.
    public struct Parameter: Equatable, Sendable {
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

        /// Its value as a share of its range (0 … 1).
        public var share: Double {
            max > min ? Swift.min(Swift.max((value - min) / (max - min), 0), 1) : 0
        }
    }

    /// The values for `target`'s parameters (by its index) from `source`'s of the same name: the
    /// same share of each one's range. Parameters without a match are left out.
    public static func transfer(from source: [Parameter], to target: [Parameter]) -> [Int: Double] {
        var byName: [String: Parameter] = [:]
        for parameter in source {
            let key = normalized(parameter.name)
            if !key.isEmpty, byName[key] == nil { byName[key] = parameter }
        }
        var result: [Int: Double] = [:]
        for (index, parameter) in target.enumerated() {
            guard let match = byName[normalized(parameter.name)] else { continue }
            result[index] = parameter.min + match.share * (parameter.max - parameter.min)
        }
        return result
    }
}
