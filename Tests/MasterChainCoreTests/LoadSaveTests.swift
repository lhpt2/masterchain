@testable import MasterChainCore
import XCTest

/// Presets, chains and scenes through real files: saved into a folder of their own, read back,
/// and what comes back is what went in.
final class LoadSaveTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MasterChainTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private let warm = EQProfile(name: "Warm", gains: [6, 4, 2, 0, 0, -1, -2, 0, 1, 3], preamp: -4.5)

    private var effects: [EffectSlot] {
        [EffectSlot(kind: .eq(profileID: warm.id), inputGain: -2, outputGain: 1),
         EffectSlot(kind: .jsfx(path: "/fx/loser/3BandEQ", sliders: [0: -12, 2: 4.5]), bypassed: true, wet: 0.4)]
    }

    // MARK: Chains (REAPER FX chains)

    func testChainThroughAFile() throws {
        let preset = ChainPreset(name: "Vocal / Live", chain: effects, profiles: [warm])
        let url = folder.appendingPathComponent(Reaper.chainFileName(for: preset.name))
        try Data(XCTUnwrap(Reaper.rfx(for: preset)).utf8).write(to: url, options: .atomic)
        XCTAssertEqual(url.lastPathComponent, "Vocal - Live.RfxChain")

        let read = try XCTUnwrap(Reaper.chain(fromRfx: String(decoding: Data(contentsOf: url), as: UTF8.self), name: "Vocal - Live"))
        XCTAssertEqual(read.skipped, 0)
        let (slots, profiles) = read.chain.instantiate()
        XCTAssertEqual(slots.count, 2)
        // The EQ: its own settings again, under its new slot, with its gain staging.
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles[0].gains, warm.gains)
        XCTAssertEqual(profiles[0].preamp, warm.preamp)
        XCTAssertEqual(slots[0].eqProfileID, profiles[0].id)
        XCTAssertEqual(slots[0].inputGain, -2)
        XCTAssertEqual(slots[0].outputGain, 1)
        XCTAssertEqual(slots[0].wet, 1)
        // The JSFX: path, changed sliders, bypass, dry/wet.
        XCTAssertEqual(slots[1].kind, .jsfx(path: "/fx/loser/3BandEQ", sliders: [0: -12, 2: 4.5]))
        XCTAssertTrue(slots[1].bypassed)
        XCTAssertEqual(slots[1].wet, 0.4, accuracy: 1e-9)
    }

    func testChainSavedTwiceIsTheSame() throws {
        let preset = ChainPreset(name: "x", chain: effects, profiles: [warm])
        // Read, saved again, read again: the same file.
        let once = try XCTUnwrap(Reaper.chain(fromRfx: XCTUnwrap(Reaper.rfx(for: preset)), name: "x"))
        let twice = try XCTUnwrap(Reaper.chain(fromRfx: XCTUnwrap(Reaper.rfx(for: once.chain)), name: "x"))
        XCTAssertEqual(twice.chain.slots.count, once.chain.slots.count)
        XCTAssertEqual(twice.chain.slots.last, once.chain.slots.last)
    }

    func testForeignChainFile() {
        // Not a chain at all: no effects in it.
        XCTAssertEqual(Reaper.chain(fromRfx: "just some text", name: "t")?.chain.slots.count, 0)
    }

    // MARK: Presets (REAPER's preset files; factory libraries)

    func testFactoryLibraryThroughAFile() {
        let bank = RPL.Bank(name: "MasterChain EQ", presets: [
            RPL.Preset(name: "Warm", sliders: [0: 6, 1: 4, 10: -4.5]),
            RPL.Preset(name: "Bright \"air\" – 2", sliders: [9: 3.25]),
            RPL.Preset(name: "Flat", sliders: [:]),
        ])
        let url = folder.appendingPathComponent("Effects/eq.rpl")
        XCTAssertNoThrow(try RPL.save(bank, to: url))
        let read = RPL.load(url)
        XCTAssertEqual(read?.name, bank.name)
        XCTAssertEqual(read?.presets.map(\.name), bank.presets.map(\.name))
        for (got, want) in zip(read?.presets ?? [], bank.presets) {
            XCTAssertEqual(got.sliders.count, want.sliders.count, got.name)
            for (index, value) in want.sliders {
                XCTAssertEqual(got.sliders[index] ?? .nan, value, accuracy: 1e-6, "\(got.name) slider \(index)")
            }
        }
    }

    func testYourPresetsThroughAREAPERPresetFile() throws {
        let url = folder.appendingPathComponent("presets/" + Reaper.presetFileName(forJSFX: "loser/3BandEQ"))
        XCTAssertEqual(url.lastPathComponent, "js-loser_3BandEQ.ini")
        let presets = [Reaper.Preset(name: "A", sliders: [0: 1]), Reaper.Preset(name: "B", sliders: [0: 2], data: Data([0, 1, 255]))]
        try Reaper.savePresets(presets, to: url)
        XCTAssertEqual(Reaper.loadPresets(url), presets)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).hasPrefix("[General]\nNbPresets=2"))
        // No presets left: the file goes.
        try Reaper.savePresets([], to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testMissingOrForeignPresetFile() throws {
        XCTAssertNil(RPL.load(folder.appendingPathComponent("none.rpl")))
        let url = folder.appendingPathComponent("text.rpl")
        try Data("just some text".utf8).write(to: url)
        XCTAssertNil(RPL.load(url))
        XCTAssertEqual(Reaper.loadPresets(folder.appendingPathComponent("none.ini")), [])
    }

    // MARK: Scenes

    private func fullScene() -> MasterChainScene {
        let app = MixSource(kind: .app(bundleID: "com.apple.Music", name: "Music"), gainDB: -3, pan: -0.25, chain: "app:com.apple.Music")
        let input = MixSource(kind: .inputPair(firstChannel: 0), gainDB: 2, muted: true)
        let music = InputMix(name: "Music", sources: [app, input], volumeDB: -6, pan: 0.1, outputPairs: [0, 1])
        let sourceChain = MasterChainScene.SourceChainPreset(key: "app:com.apple.Music",
                                                             chain: ChainPreset(name: "Music", chain: effects, profiles: [warm]),
                                                             bypassed: false, autoGain: true)
        var scene = MasterChainScene(
            name: "Live: Stage", deviceName: "Scarlett 4i4 USB", routes: [1, 2, 64, 65],
            volumes: [PairVolume(level: 0.8, muted: false, followsVolumeKeys: true, mono: true),
                      PairVolume(level: 0.5, muted: true, followsVolumeKeys: false)],
            chains: [ChainPreset(name: "Monitors", chain: effects, profiles: [warm]), ChainPreset(name: "Phones", slots: [])],
            chainBypassed: [false, true], autoGain: [true, false],
            colorCoding: true, pairColors: ["0": "#3366CC", "mix": "#CC3333"],
            display: .init(glassWindows: true, minimalTitleBars: false, reduceGraphics: false, showGainStaging: true, menuEffectsMode: "list"),
            capture: .init(uid: "BlackHole16ch_UID", name: "BlackHole 16ch"),
            mixer: .init(mixes: [music], chains: [sourceChain], inputGains: ["app:com.apple.Music": -1.5]),
        )
        scene.channelNames = ["Scarlett": ["out1": "Monitor L", "out2": "Monitor R", "in1": "Mic"]]
        scene.overview = Data("{\"columns\":[1,2]}".utf8)
        scene.allSettings = ["safetyMute": .bool(true), "oscPort": .number(8000), "appRules": .array([.object(["name": .string("Music")])])]
        return scene
    }

    func testSceneThroughAFile() throws {
        let scene = fullScene()
        let url = folder.appendingPathComponent(MasterChainScene.fileName(for: scene.name))
        try scene.fileData().write(to: url, options: .atomic)
        XCTAssertEqual(url.pathExtension, MasterChainScene.fileExtension)
        // CSON: readable keys, no braces around the whole file
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("capture:") || text.contains("\nname: "), text)

        let read = try MasterChainScene.decode(Data(contentsOf: url))
        XCTAssertEqual(read, scene)
        // Every part it has (no launch choice set: no launch part).
        XCTAssertEqual(read.savedParts, Set(ScenePart.allCases).subtracting([.windows, .launch]))
        XCTAssertEqual(read.mixer?.mixes.first?.sources.map(\.kind.key), ["app:com.apple.Music", "inputs:0"])
        XCTAssertEqual(read.mixer?.mixes.first?.outputPairs, [0, 1])
        XCTAssertEqual(read.mixer?.inputGains["app:com.apple.Music"], -1.5)
        XCTAssertEqual(read.volumes[0].mono, true)
        XCTAssertEqual(read.channelNames?["Scarlett"]?["out1"], "Monitor L")
        XCTAssertEqual(read.chains[0].slots.count, 2)
    }

    func testSceneWithChosenPartsSaysSo() throws {
        var scene = fullScene()
        scene.parts = [ScenePart.outputs.rawValue, ScenePart.mixer.rawValue]
        let read = try MasterChainScene.decode(scene.encoded())
        XCTAssertEqual(read.savedParts, [.outputs, .mixer])
    }

    func testSceneSavedTwiceIsTheSame() throws {
        let once = try MasterChainScene.decode(fullScene().encoded())
        XCTAssertEqual(try MasterChainScene.decode(once.encoded()), once)
    }

    func testMinimalSceneOfAnEarlierVersionLoads() throws {
        let json = #"{"name":"Old","deviceName":"MacBook Pro Speakers","routes":[1,2],"volumes":[{"level":1,"muted":false}],"chains":[{"name":"x","slots":[]}],"chainBypassed":[false],"autoGain":[false],"colorCoding":false,"pairColors":{},"version":1}"#
        let scene = try MasterChainScene.decode(Data(json.utf8))
        XCTAssertEqual(scene.name, "Old")
        XCTAssertNil(scene.mixer)
        XCTAssertNil(scene.channelNames)
        XCTAssertFalse(scene.savedParts.contains(.mixer))
        XCTAssertTrue(scene.savedParts.contains(.outputs))
    }
}
