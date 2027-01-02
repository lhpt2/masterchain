import Foundation

/// The names of output pairs, from their channels' names.
public enum OutputNames {
    /// An output pair's name from its channels' names (your own or the interface's), shortened
    /// where they share a beginning ("Main L", "Main R": "Main L/R"); nil while they are only
    /// numbered.
    /// - Parameters:
    ///   - channelNames: the interface's output channels' names as the lists show them ("3: Monitor L").
    ///   - numberedName: what a channel without a name of its own is called ("Output 3").
    /// A mono output (`mono`): its left channel's name alone (its right is a placeholder).
    public static func pairName(_ pair: Int, channelNames names: [String], mono: Bool = false, numberedName: (Int) -> String) -> String? {
        let channels = (mono ? [pair * 2] : [pair * 2, pair * 2 + 1]).filter { $0 >= 0 && $0 < names.count }
        // The lists say "3: Monitor L" (or "Output 3" without a name): the name alone.
        func nameOf(_ channel: Int) -> String? {
            let name = names[channel], number = "\(channel + 1): "
            if name.hasPrefix(number) {
                return String(name.dropFirst(number.count))
            }
            return name == numberedName(channel + 1) ? nil : name
        }
        guard channels.contains(where: { nameOf($0) != nil }) else { return nil }
        let given = channels.map { nameOf($0) ?? String($0 + 1) }
        guard given.count == 2 else { return given.first }
        let common = given[0].commonPrefix(with: given[1])
        // Cut where a word ends, so "Main L" / "Main R" keeps "Main " and not "Main L"'s half.
        if let space = common.lastIndex(of: " "), common.distance(from: common.startIndex, to: space) >= 2 {
            let prefix = String(common[...space])
            return prefix + given.map { String($0.dropFirst(prefix.count)) }.joined(separator: "/")
        }
        return given.joined(separator: " / ")
    }
}

extension InputMix.RouteBit {
    /// A mix's points on a pair with the pair's left and right swapped: what went to its left
    /// goes to its right, and back.
    public static func mirrored(_ bits: Int) -> Int {
        var swapped = 0
        if bits & leftToLeft != 0 { swapped |= leftToRight }
        if bits & leftToRight != 0 { swapped |= leftToLeft }
        if bits & rightToLeft != 0 { swapped |= rightToRight }
        if bits & rightToRight != 0 { swapped |= rightToLeft }
        return swapped
    }
}
