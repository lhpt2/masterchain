@testable import MasterChainCore
import XCTest

final class InterfaceCombinationTests: XCTestCase {
    private let a = InterfaceCombination.Member(uid: "A", name: "Alpha", outputNames: ["1", "2"], inputNames: ["1"])
    private let b = InterfaceCombination.Member(uid: "B", name: "Beta", outputNames: ["1", "2", "3"], inputNames: [])

    private func combination() -> InterfaceCombination {
        var combination = InterfaceCombination()
        combination.members = [a, b]
        return combination
    }

    func testChannelsInOrderUntilSetByHand() {
        let channels = combination().channels(inputs: false)
        XCTAssertEqual(channels.map(\.device), ["A", "A", "B", "B", "B"])
        XCTAssertEqual(channels.map(\.index), [0, 1, 0, 1, 2])
        XCTAssertEqual(combination().number(of: "B", index: 1, inputs: false), 3)
    }

    func testAnInterfaceChannelOnOneChannelOnly() {
        var combination = combination()
        let one = InterfaceCombination.Channel(device: "A", index: 0)
        combination.setChannels([one, one, .init(device: "B", index: 0)], inputs: false, keeping: 1)
        XCTAssertEqual(combination.outputChannels?.map(\.device), [nil, "A", "B"])
    }

    func testAppendsOnlyNewChannels() {
        var combination = InterfaceCombination()
        combination.members = [a]
        combination.setChannels([.init(device: "A", index: 1)], inputs: false)
        combination.appendChannels(of: a, inputs: false)
        XCTAssertEqual(combination.channels(inputs: false).map(\.index), [1, 0])
    }

    func testClockOrder() {
        var combination = combination()
        XCTAssertEqual(combination.clock(among: ["B", "A"]), "A")
        combination.clockPriority = ["B"]
        XCTAssertEqual(combination.clockOrder, ["B", "A"])
        XCTAssertEqual(combination.clock(among: ["A"]), "A")
    }

    func testReplaceUIDMovesEverything() {
        var combination = combination()
        combination.clockUID = "A"
        combination.setChannels(InterfaceCombination.inOrder([a], inputs: false), inputs: false)
        combination.replaceUID("A", with: "A2")
        XCTAssertEqual(combination.members.first?.uid, "A2")
        XCTAssertEqual(combination.outputChannels?.compactMap(\.device), ["A2", "A2"])
        XCTAssertEqual(combination.clockUID, "A2")
    }

    func testFeedbackInputs() {
        var combination = InterfaceCombination()
        combination.members = [a]
        XCTAssertEqual(combination.feedbackInputs { $0 == "A" }, [0])
        XCTAssertEqual(combination.feedbackInputs { _ in false }, [])
    }
}
