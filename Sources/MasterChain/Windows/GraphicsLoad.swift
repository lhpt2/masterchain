import Foundation
import MasterChainFoundation

/// "Reduce graphics load" (menu): plugin graphics, meters and previews refresh less often, to
/// keep the Mac responsive with many plugins on screen. Audio is not affected.
enum GraphicsLoad {
    static let defaultsKey = "reduceGraphics"

    /// The real-time mode (Settings → Audio) reduces them too: audio first.
    static let realtimeKey = "realtimeMode"

    static var reduced: Bool {
        Stored.defaults.bool(forKey: defaultsKey) || Stored.defaults.bool(forKey: realtimeKey)
    }

    /// Settings → Windows: how often meters refresh, and at most plugin graphics (per second).
    static let meterRateKey = "meterFrameRate"
    static let graphicsRateKey = "graphicsFrameRate"
    static let defaultMeterRate = 20
    static let defaultGraphicsRate = 30

    static var meterRate: Int {
        let saved = Stored.defaults.integer(forKey: meterRateKey)
        return saved > 0 ? saved : defaultMeterRate
    }

    static var graphicsRate: Int {
        let saved = Stored.defaults.integer(forKey: graphicsRateKey)
        return saved > 0 ? saved : defaultGraphicsRate
    }

    /// Frames per second for plugin graphics that ask for `requested` (at most as set; reduced:
    /// at most 15).
    static func frameRate(requested: Int) -> Int {
        max(1, min(requested, reduced ? min(graphicsRate, 15) : graphicsRate))
    }

    /// Refresh interval of level meters (as set; reduced: at most 10 a second).
    static var meterInterval: Double {
        1.0 / Double(max(1, reduced ? min(meterRate, 10) : meterRate))
    }
}
