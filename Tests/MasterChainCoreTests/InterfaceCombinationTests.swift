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

    // MARK: Mono outputs

    func testAMonoOutputPlaysOnItsFirstChannelOnly() {
        var combination = combination() // A1 A2 B1 B2 B3
        combination.setMonoOutput(true, pair: 1)
        let channels = combination.channels(inputs: false)
        XCTAssertEqual(channels.map(\.device), ["A", "A", "B", nil, "B"])
        XCTAssertEqual(channels.map(\.mono), [nil, nil, true, nil, nil])
        XCTAssertTrue(combination.isMonoOutput(1))
        XCTAssertFalse(combination.isMonoOutput(0))
        XCTAssertEqual(combination.monoOutputMask, 0b10)
        // Stereo again: the second channel stays a placeholder until put somewhere.
        combination.setMonoOutput(false, pair: 1)
        XCTAssertEqual(combination.monoOutputMask, 0)
        XCTAssertEqual(combination.channels(inputs: false).map(\.device), ["A", "A", "B", nil, "B"])
    }

    func testMonoOnlyOnAPairsFirstChannel() {
        var combination = combination()
        combination.setChannels([.init(device: "A", index: 0), .init(device: "A", index: 1, mono: true)], inputs: false)
        XCTAssertEqual(combination.outputChannels?.map(\.mono), [nil, nil])
        XCTAssertEqual(combination.outputChannels?.map(\.device), ["A", "A"])
        // A channel put on the mono output's second place plays nowhere.
        combination.setChannels([.init(device: "A", index: 0, mono: true), .init(device: "B", index: 0)], inputs: false)
        XCTAssertEqual(combination.outputChannels?.map(\.device), ["A", nil])
    }

    func testOutputsAddedAndRemovedAsPairs() {
        var combination = combination() // 5 channels: 1/2, 3/4, 5
        combination.appendOutput(mono: true)
        XCTAssertEqual(combination.channels(inputs: false).count, 8)
        XCTAssertEqual(combination.monoOutputMask, 0b1000)
        combination.appendOutput(mono: false)
        XCTAssertEqual(combination.channels(inputs: false).count, 10)
        XCTAssertEqual(combination.monoOutputMask, 0b1000)
        // Output 3/4 out: the mono output moves up one.
        combination.removeOutput(1)
        XCTAssertEqual(combination.channels(inputs: false).count, 8)
        XCTAssertEqual(combination.monoOutputMask, 0b100)
    }

    func testMonoKeptWhenItsInterfaceChannelIsTaken() {
        var combination = combination()
        combination.setMonoOutput(true, pair: 0)
        var channels = combination.channels(inputs: false)
        channels[2] = .init(device: "A", index: 0) // A1 now also on channel 3
        combination.setChannels(channels, inputs: false, keeping: 2)
        XCTAssertEqual(combination.outputChannels?.first?.device, nil)
        XCTAssertEqual(combination.outputChannels?.first?.mono, true)
    }

    func testMonoSavedAndReadBack() throws {
        var combination = combination()
        combination.setMonoOutput(true, pair: 2)
        let data = try JSONEncoder().encode(combination)
        XCTAssertEqual(try JSONDecoder().decode(InterfaceCombination.self, from: data).monoOutputMask, 0b100)
        // Saved before: no mono outputs.
        let old = try JSONDecoder().decode(InterfaceCombination.self, from: Data(#"{"members":[],"outputChannels":[{"device":"A","index":0}]}"#.utf8))
        XCTAssertEqual(old.monoOutputMask, 0)
    }

    // MARK: Surround outputs

    private func eight() -> InterfaceCombination {
        var combination = InterfaceCombination()
        combination.members = [.init(uid: "S", name: "Surround", outputNames: (1 ... 8).map(String.init), inputNames: [])]
        return combination
    }

    func testASurroundOutputTakesThePairsAfterIt() {
        var combination = eight()
        combination.setOutputWidth(6, pair: 0)
        XCTAssertEqual(combination.output(ofPair: 0).width, 6)
        XCTAssertEqual(combination.output(ofPair: 2).pair, 0)
        XCTAssertEqual(combination.output(ofPair: 3).pair, 3)
        XCTAssertEqual(combination.outputLeads, [0, 0, 0, 3])
        // Its channels stay on the interface channels they were on.
        XCTAssertEqual(combination.channels(inputs: false).map(\.index), [0, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(InterfaceCombination.outputLayout(combination.channels(inputs: false)).map(\.width), [6, 2])
        // Back to stereo: its pairs are outputs of their own again.
        combination.setOutputWidth(2, pair: 1)
        XCTAssertEqual(combination.outputLeads, [0, 1, 2, 3])
    }

    func testASurroundOutputAtTheEndGetsItsChannels() {
        var combination = eight()
        combination.setOutputWidth(8, pair: 2)
        let channels = combination.channels(inputs: false)
        XCTAssertEqual(channels.count, 12)
        XCTAssertEqual(channels[8].device, nil)
        XCTAssertEqual(combination.outputLeads, [0, 1, 2, 2, 2, 2])
        combination.removeOutput(3)
        XCTAssertEqual(combination.channels(inputs: false).count, 4)
    }

    func testSurroundAddedAndFlagsOnlyOnItsFirstChannel() {
        var combination = InterfaceCombination()
        combination.appendOutput(width: 2)
        combination.appendOutput(width: 6)
        XCTAssertEqual(combination.channels(inputs: false).count, 8)
        XCTAssertEqual(combination.outputLeads, [0, 1, 1, 1])
        var channels = combination.channels(inputs: false)
        channels[4].mono = true // inside the surround output: not an output of its own
        combination.setChannels(channels, inputs: false)
        XCTAssertEqual(combination.monoOutputMask, 0)
        XCTAssertEqual(combination.output(ofPair: 2).pair, 1)
        // A width that isn't one: stereo.
        channels = combination.channels(inputs: false)
        channels[2].width = 5
        combination.setChannels(channels, inputs: false)
        XCTAssertEqual(combination.outputLeads, [0, 1, 2, 3])
    }
}
