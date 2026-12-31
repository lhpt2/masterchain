import Foundation
import MasterChainCore
import MasterChainFoundation

/// Recall Safe: outputs and mixes that loading a scene leaves as they are – their routing,
/// volume and chains (an output), their sources, levels and chain (a mix). As on a desk.
extension RouterModel {
    var recallSafe: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.recallSafe) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Keys.recallSafe) }
    }

    static func recallSafeKey(pair: Int) -> String {
        "out:\(pair)"
    }

    static func recallSafeKey(mix: UUID) -> String {
        "mix:" + mix.uuidString
    }

    func isRecallSafe(pair: Int) -> Bool {
        recallSafe.contains(Self.recallSafeKey(pair: pair))
    }

    func isRecallSafe(mix: UUID) -> Bool {
        recallSafe.contains(Self.recallSafeKey(mix: mix))
    }

    func setRecallSafe(_ on: Bool, key: String) {
        var set = recallSafe
        if on { set.insert(key) } else { set.remove(key) }
        recallSafe = set
        mixerState.recallSafeVersion += 1
    }
}
