@testable import MasterChainCore
import XCTest

final class SceneLibraryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("scenes-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testScenesByNameAndKind() throws {
        let library = SceneLibrary(folder: folder)
        XCTAssertTrue(library.scenes().isEmpty)
        library.ensureFolder()
        try Data("{\n  \"settingsOnly\" : true\n}".utf8).write(to: library.url(forName: "b settings"))
        try Data("{}".utf8).write(to: library.url(forName: "A Room"))
        try Data().write(to: folder.appendingPathComponent("notes.txt"))
        XCTAssertEqual(library.scenes().map(\.name), ["A Room", "b settings"])
        XCTAssertEqual(library.scene(named: "a room")?.name, "A Room")
        XCTAssertNil(library.scene(named: "none"))
        XCTAssertTrue(SceneLibrary.isSettingsOnly(library.url(forName: "b settings")))
        XCTAssertFalse(SceneLibrary.isSettingsOnly(library.url(forName: "A Room")))
    }
}
