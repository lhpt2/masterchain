@testable import MasterChainCore
import XCTest

final class ChainLibraryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chains-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testBothFoldersSameNameOnceOrWithItsFolder() throws {
        let own = ChainLibrary(folder: root.appendingPathComponent("own"))
        let reaper = ChainLibrary(folder: root.appendingPathComponent("reaper"))
        own.ensureFolder()
        reaper.ensureFolder()
        try Data("a".utf8).write(to: own.url(forName: "Voice"))
        try Data("b".utf8).write(to: reaper.url(forName: "voice"))
        try Data("c".utf8).write(to: reaper.url(forName: "Bass"))
        try Data().write(to: reaper.folder.appendingPathComponent("readme.txt"))

        let library = ChainLibrary(folder: reaper.folder, otherFolders: [own.folder, reaper.folder])
        XCTAssertEqual(library.otherFolders, [own.folder])
        // The same name with other contents: shown again, with its folder's name.
        XCTAssertEqual(library.chains().map(\.name), ["Bass", "voice", "Voice — own"])
        XCTAssertEqual(library.chain(fileName: own.url(forName: "Voice").lastPathComponent)?.resolvingSymlinksInPath().path,
                       own.url(forName: "Voice").resolvingSymlinksInPath().path)
        // The same contents: once.
        try Data("c".utf8).write(to: own.url(forName: "Bass"))
        XCTAssertEqual(library.chains().map(\.name), ["Bass", "voice", "Voice — own"])
        // (the temporary folder may come back as /private/var/…: compared by path)
        XCTAssertEqual(library.chain(fileName: reaper.url(forName: "Bass").lastPathComponent)?.resolvingSymlinksInPath().path,
                       reaper.url(forName: "Bass").resolvingSymlinksInPath().path)
    }
}
