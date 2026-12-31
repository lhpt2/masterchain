import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// Which pair and which slot the editor shows.
@MainActor
package final class EffectsSelection: ObservableObject {
    @Published package var pair = 0
    @Published package var slotID: UUID?
    /// Open plugin browser, if any.
    @Published package var jsfxBrowser: JSFXBrowserMode?

    /// (Written out: a class's own initializer isn't seen outside its module.)
    package init() {}
}

/// What the plugin browser is used for.
package enum JSFXBrowserMode: Identifiable, Equatable {
    case add
    case replace(slotID: UUID)

    package var id: String {
        switch self {
        case .add: "add"
        case let .replace(slotID): slotID.uuidString
        }
    }
}
