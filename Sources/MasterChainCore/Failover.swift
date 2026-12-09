import Foundation

/// What to play on when interfaces come and go: the chosen one gone → its fallback (if set and
/// there); back → on it again.
public enum Failover: Equatable, Sendable {
    /// Back on the chosen interface (`original`), from the fallback.
    case back(original: String)
    /// On the fallback while `gone` is missing.
    case toFallback(String, gone: String)

    /// The switch to make, if any. `selected`: the interface played on now (`selectedThere`:
    /// whether it can be played on); `present`: the interfaces there; `failoverFrom`: the one the fallback stands in for; `wanted`: audio
    /// runs or should.
    public static func decide(selected: String, selectedThere: Bool, present: Set<String>, failoverFrom: String?,
                              fallback: String, wanted: Bool) -> Failover?
    {
        if let original = failoverFrom, present.contains(original) {
            return .back(original: original)
        }
        guard wanted, !selectedThere, failoverFrom == nil, !fallback.isEmpty, fallback != selected,
              present.contains(fallback) else { return nil }
        return .toFallback(fallback, gone: selected)
    }

    /// How long to wait before trying a failed start again (`attempt` from 1; nil: no more).
    public static func retryDelay(attempt: Int) -> Double? {
        let delays = [2.0, 5.0, 10.0]
        return attempt >= 1 && attempt <= delays.count ? delays[attempt - 1] : nil
    }
}
