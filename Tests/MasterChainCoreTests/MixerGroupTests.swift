@testable import MasterChainCore
import XCTest

final class MixerGroupTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()

    func testLinksAndMutes() {
        let groups = [MixerGroup(name: "Link 1", kind: .link, members: [a, b]),
                      MixerGroup(name: "Mute 1", kind: .mute, members: [b, c], muted: true),
                      MixerGroup(name: "Mute 2", kind: .mute, members: [a])]
        XCTAssertEqual(groups.linkedMixes(of: a), [b])
        XCTAssertEqual(groups.linkedMixes(of: c), [])
        XCTAssertEqual(groups.muteGroups(of: a).map(\.name), ["Mute 2"])
        XCTAssertTrue(groups.mutes(c))
        XCTAssertFalse(groups.mutes(a))
    }

    func testShortName() {
        XCTAssertEqual(MixerGroup(name: "Mute 2", kind: .mute).shortName, "M2")
        XCTAssertEqual(MixerGroup(name: "Dr", kind: .mute).shortName, "Dr")
    }

    func testStoredGroupsOfAnOldKindAreLeftOut() throws {
        let kept = MixerGroup(name: "Link 1", kind: .link, members: [a])
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode([kept])) as! [[String: Any]]
        stored.append(["id": UUID().uuidString, "name": "VCA 1", "kind": "vca", "members": [], "muted": false])
        XCTAssertEqual(MixerGroup.decodeAll(try JSONSerialization.data(withJSONObject: stored)), [kept])
        XCTAssertEqual(MixerGroup.decodeAll(nil), [])
    }
}
