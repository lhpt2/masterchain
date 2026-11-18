import Foundation

/// "Reduce graphics load" (menu): plugin graphics, meters and previews refresh less often, to
/// keep the Mac responsive with many plugins on screen. Audio is not affected.
enum GraphicsLoad {
    static let defaultsKey = "reduceGraphics"

    static var reduced: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Frames per second for plugin graphics that ask for `requested`.
    static func frameRate(requested: Int) -> Int { reduced ? min(requested, 15) : requested }

    /// Refresh interval of level meters.
    static var meterInterval: Double { reduced ? 1.0 / 10 : 1.0 / 30 }
}
