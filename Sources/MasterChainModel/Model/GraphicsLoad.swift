import Foundation
import MasterChainFoundation

/// "Reduce graphics load" (menu): plugin graphics, meters and previews refresh less often, to
/// keep the Mac responsive with many plugins on screen. Audio is not affected.
package enum GraphicsLoad {
    /// Reduced: by the menu's setting, or by the real-time mode (Settings → Audio): audio first.
    package static var reduced: Bool {
        Stored.defaults.bool(forKey: Keys.reduceGraphics) || Stored.defaults.bool(forKey: Keys.realtimeMode)
    }

    /// Settings → Windows: how often meters refresh, and at most plugin graphics (per second).
    package static let meterRateKey = "meterFrameRate"
    package static let graphicsRateKey = "graphicsFrameRate"
    package static let defaultMeterRate = 20
    package static let defaultGraphicsRate = 30

    package static var meterRate: Int {
        let saved = Stored.defaults.integer(forKey: meterRateKey)
        return saved > 0 ? saved : defaultMeterRate
    }

    package static var graphicsRate: Int {
        let saved = Stored.defaults.integer(forKey: graphicsRateKey)
        return saved > 0 ? saved : defaultGraphicsRate
    }

    /// Frames per second for plugin graphics that ask for `requested` (at most as set; reduced:
    /// at most 15).
    package static func frameRate(requested: Int) -> Int {
        max(1, min(requested, reduced ? min(graphicsRate, 15) : graphicsRate))
    }

    /// Refresh interval of level meters (as set; reduced: at most 10 a second).
    package static var meterInterval: Double {
        1.0 / Double(max(1, reduced ? min(meterRate, 10) : meterRate))
    }
}
