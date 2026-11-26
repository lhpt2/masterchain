import Foundation

/// "Reduce graphics load" (menu): plugin graphics, meters and previews refresh less often, to
/// keep the Mac responsive with many plugins on screen. Audio is not affected.
enum GraphicsLoad {
    static let defaultsKey = "reduceGraphics"

    /// The real-time mode (Settings → Audio) reduces them too: audio first.
    static let realtimeKey = "realtimeMode"

    static var reduced: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey) || UserDefaults.standard.bool(forKey: realtimeKey)
    }

    /// Frames per second for plugin graphics that ask for `requested` (at most 30: more costs the
    /// Mac a lot and shows little).
    static func frameRate(requested: Int) -> Int { min(requested, reduced ? 15 : 30) }

    /// Refresh interval of level meters (20 a second is smooth enough; audio comes first).
    static var meterInterval: Double { reduced ? 1.0 / 10 : 1.0 / 20 }
}
