import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// Which pair and which slot the editor shows.
@MainActor
final class EffectsSelection: ObservableObject {
    @Published var pair = 0
    @Published var slotID: UUID?
    /// Open plugin browser, if any.
    @Published var jsfxBrowser: JSFXBrowserMode?
}

/// What the plugin browser is used for.
enum JSFXBrowserMode: Identifiable, Equatable {
    case add
    case replace(slotID: UUID)

    var id: String {
        switch self {
        case .add: "add"
        case let .replace(slotID): slotID.uuidString
        }
    }
}
