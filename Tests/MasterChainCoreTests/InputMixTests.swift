import XCTest
@testable import MasterChainCore

final class InputMixTests: XCTestCase {
    func testSourceGainsAndPanAsBalance() {
        XCTAssertEqual(MixSource(kind: .input(channel: 0)).channelGains.left, 1)
        let left = MixSource(kind: .input(channel: 0), gainDB: -6.0206, pan: -0.5).channelGains
        XCTAssertEqual(left.left, 0.5, accuracy: 1e-4)
        XCTAssertEqual(left.right, 0.25, accuracy: 1e-4)
        let muted = MixSource(kind: .app(bundleID: "a", name: "A"), muted: true).channelGains
        XCTAssertEqual(muted.left, 0)
        XCTAssertEqual(muted.right, 0)
    }

    func testMixGainOutputsAndApps() {
        var mix = InputMix(name: "Stream", sources: [
            MixSource(kind: .app(bundleID: "com.spotify.client", name: "Spotify")),
            MixSource(kind: .input(channel: 1)),
            MixSource(kind: .app(bundleID: "com.hnc.Discord", name: "Discord")),
        ], outputPairs: [0, 2, 99])
        XCTAssertEqual(mix.outputPairMask, 0b101)
        XCTAssertEqual(mix.appBundleIDs, ["com.spotify.client", "com.hnc.Discord"])
        XCTAssertEqual(mix.gain, 1)
        mix.muted = true
        XCTAssertEqual(mix.gain, 0)
        let other = InputMix(name: "Phones", sources: [MixSource(kind: .app(bundleID: "com.hnc.Discord", name: "Discord"))])
        // An application in several mixes is captured once.
        XCTAssertEqual(InputMixStorage.capturedApps([mix, other]), ["com.spotify.client", "com.hnc.Discord"])
    }

    func testHelpersBelongToTheirApplication() {
        XCTAssertTrue(InputMixStorage.process("com.google.Chrome", belongsTo: "com.google.Chrome"))
        XCTAssertTrue(InputMixStorage.process("com.google.Chrome.helper.renderer", belongsTo: "com.google.Chrome"))
        XCTAssertFalse(InputMixStorage.process("com.google.Chromecast", belongsTo: "com.google.Chrome"))
    }

    func testStorageRoundTripAndMissingFields() throws {
        let kind = MixSource.Kind.inputPair(firstChannel: 2)
        let setup = InputMixSetup(mixes: [InputMix(name: "A", sources: [MixSource(kind: kind, gainDB: -3, pan: 0.2)],
                                                   volumeDB: -1, outputPairs: [1])],
                                  chains: [SourceChain(key: kind.key, bypassed: true)])
        XCTAssertEqual(InputMixStorage.decode(InputMixStorage.encode(setup)), setup)
        // The first version saved only the mixes.
        let old = try XCTUnwrap(#"[{"name": "B"}]"#.data(using: .utf8))
        XCTAssertEqual(InputMixStorage.decode(old).mixes.first?.name, "B")
        // nothing saved: no mixes, the stereo mix as new (its ID is new each time)
        let empty = InputMixStorage.decode(nil)
        XCTAssertTrue(empty.mixes.isEmpty && empty.chains.isEmpty)
        XCTAssertEqual(empty.main.name, InputMixSetup().main.name)
    }

    func testASourceInSeveralMixesIsOneSource() {
        let discord = MixSource.Kind.app(bundleID: "com.hnc.Discord", name: "Discord")
        let mixes = [
            InputMix(name: "Stream", sources: [MixSource(kind: .input(channel: 0)), MixSource(kind: discord)]),
            InputMix(name: "Phones", sources: [MixSource(kind: discord, gainDB: -6)]),
        ]
        XCTAssertEqual(InputMixStorage.sources(mixes).map(\.chainKey), ["input:0", "app:com.hnc.Discord"])
        // With a chain of its own in one mix: two sources (two chains), one application.
        var own = mixes
        own[1].sources[0].chain = MixSource.newChainKey(for: discord)
        XCTAssertEqual(InputMixStorage.sources(own).count, 3)
        XCTAssertEqual(InputMixStorage.capturedApps(own), ["com.hnc.Discord"])
        XCTAssertNotEqual(MixSource.Kind.input(channel: 0).key, MixSource.Kind.inputPair(firstChannel: 0).key)
    }

    func testMixesAsRoutingSources() {
        XCTAssertEqual(ChannelSource.mix(2, right: true).rawValue, 133)
        XCTAssertEqual(ChannelSource(rawValue: 133)?.mixSide?.index, 2)
        XCTAssertEqual(ChannelSource.mix(0, right: false).label, "Mix 1 L")
        XCTAssertNil(ChannelSource.mix(0, right: false).inputIndex)
        XCTAssertEqual(ChannelSource.input(63).rawValue, 127)
        XCTAssertNil(ChannelSource.input(1).mixSide)
    }

    func testDevicesAreCapturedLikeApplications() {
        let tab = MixSource.Kind.device(uid: "de.masterchain.device.tab1", name: "MasterChain Tab 1")
        let mixes = [InputMix(name: "A", sources: [MixSource(kind: .input(channel: 0)), MixSource(kind: tab),
                                                   MixSource(kind: .app(bundleID: "org.mozilla.firefox", name: "Firefox"))])]
        XCTAssertEqual(tab.key, "device:de.masterchain.device.tab1")
        XCTAssertEqual(InputMixStorage.captures(mixes), ["device:de.masterchain.device.tab1", "app:org.mozilla.firefox"])
        XCTAssertEqual(InputMixStorage.capturedApps(mixes), ["org.mozilla.firefox"])
        XCTAssertTrue(tab.isStereo)
    }

    func testSolo() {
        var mix = InputMix(name: "A", sources: [MixSource(kind: .input(channel: 0)), MixSource(kind: .input(channel: 1), solo: true)])
        XCTAssertTrue(mix.hasSoloedSource)
        XCTAssertEqual(mix.sources[0].channelGains(soloInMix: true).left, 0)
        XCTAssertEqual(mix.sources[1].channelGains(soloInMix: true).left, 1)
        XCTAssertEqual(mix.gain(soloAmongMixes: true), 0)
        mix.solo = true
        XCTAssertEqual(mix.gain(soloAmongMixes: true), 1)
        // Saved before solo existed.
        let old = try? JSONDecoder().decode(MixSource.self, from: Data(#"{"id":"\#(UUID().uuidString)","kind":{"input":{"channel":0}},"gainDB":0,"pan":0,"muted":false}"#.utf8))
        XCTAssertEqual(old?.solo, false)
    }
}
