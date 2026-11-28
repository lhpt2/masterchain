import MasterChainRust

/// A string the Rust foundation handed over, freed here (`mc_string_free`); nil for none.
public func rustString(_ text: UnsafeMutablePointer<CChar>?) -> String? {
    guard let text else { return nil }
    defer { mc_string_free(text) }
    return String(cString: text)
}
