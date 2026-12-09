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

    func testBothFoldersANameOnceTheSavingFolderWins() throws {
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
        XCTAssertEqual(library.chains().map(\.name), ["Bass", "voice"])
        XCTAssertEqual(library.chain(fileName: own.url(forName: "Voice").lastPathComponent), nil)
        // (the temporary folder may come back as /private/var/…: compared by path)
        XCTAssertEqual(library.chain(fileName: reaper.url(forName: "Bass").lastPathComponent)?.resolvingSymlinksInPath().path,
                       reaper.url(forName: "Bass").resolvingSymlinksInPath().path)
    }
}
