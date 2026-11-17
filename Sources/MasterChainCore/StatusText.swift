/// Human-readable text for a Core Audio status code, including the four-char code if printable
/// (e.g. 1852797029 → "'nope'").
public func describeOSStatus(_ status: Int32) -> String {
    let n = UInt32(bitPattern: status)
    let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xFF) }
    guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "OSStatus \(status)" }
    return "OSStatus \(status), '\(String(decoding: bytes, as: UTF8.self))'"
}
