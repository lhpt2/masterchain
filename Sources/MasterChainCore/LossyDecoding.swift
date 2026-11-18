import Foundation

/// An array that decodes the elements it can and skips the others – e.g. effects of a kind a
/// newer or bigger version of MasterChain saved. Chains and scenes thus load in every version.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    /// How many elements were left out.
    var skipped = 0

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                _ = try? container.decode(Skipped.self) // move past it
                skipped += 1
            }
        }
        self.elements = elements
    }

    /// Accepts any value.
    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
}
