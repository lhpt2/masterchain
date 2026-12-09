import Foundation

/// A file name for a name (a chain's, a scene's): characters no file name may have replaced;
/// empty: `fallback` (as the Rust foundation's `rpl::file_name`).
public func safeFileName(_ name: String, fallback: String, extension ext: String) -> String {
    let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).map { "/:\\".contains($0) ? "-" : $0 })
    return (cleaned.isEmpty ? fallback : cleaned) + "." + ext
}
