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
            let numbered = numberedName(channel + 1)
            // "Output 3 (missing)": the word and the number say nothing the pair's numbers
            // don't – its mark alone.
            if name.hasPrefix(numbered + " ("), name.hasSuffix(")") {
                return String(name.dropFirst(numbered.count + 1))
            }
            return name == numbered ? nil : name
        }
        guard channels.contains(where: { nameOf($0) != nil }) else { return nil }
        var given = channels.map { nameOf($0) ?? String($0 + 1) }
        guard given.count == 2 else { return given.first }
        if given[0] == given[1], given[0].hasPrefix("(") {
            return given[0]
        }
        // Only one of them a mark: it with its channel's number ("Main L / 4 (empty)").
        for (i, channel) in channels.enumerated() where given[i].hasPrefix("(") {
            given[i] = "\(channel + 1) \(given[i])"
        }
        // The same mark after both ("(missing)"): once, at the end – "HDMI L/R (missing)".
        if let open = given[0].lastIndex(of: "("), given[0].hasSuffix(")") {
            let mark = String(given[0][open...])
            if given[1].hasSuffix(" " + mark), given[0].count > mark.count + 1 {
                let bare = given.map { String($0.dropLast(mark.count + 1)) }
                return pairName(of: bare) + " " + mark
            }
        }
        return pairName(of: given)
    }

    /// Two channels' names as one: a shared beginning up to a word's end once.
    private static func pairName(of given: [String]) -> String {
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
