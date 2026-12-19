@testable import MasterChainCore
import XCTest

final class NewItemDefaultsTests: XCTestCase {
    func testTypedFieldsKeepTheStoredTable() {
        var defaults = NewItemDefaults()
        defaults.mixChain = "Voice"
        defaults.outputChain = "Room"
        defaults.outputPostChain = "Tape"
        defaults.limitDB = -1
        defaults.menuShows = .post
        defaults.menuView = .list
        XCTAssertEqual(defaults.table, ["mix": "Voice", "pre": "Room", "post": "Tape", "limit": "-1.0",
                                        "menuShow": "post", "menuView": "list"])
        XCTAssertEqual(NewItemDefaults(table: defaults.table), defaults)
    }

    func testEmptyAndClearedValues() {
        var defaults = NewItemDefaults(table: ["limit": "x", "menuShow": "?", "menuView": "?"])
        XCTAssertNil(defaults.limitDB)
        XCTAssertEqual(defaults.menuShows, .both)
        XCTAssertNil(defaults.menuView)
        defaults.menuShows = .both
        defaults.limitDB = nil
        defaults.menuView = nil
        XCTAssertEqual(defaults.table, [:])
    }

    func testMenuShows() {
        XCTAssertTrue(NewItemDefaults.MenuShows.both.shows(post: true))
        XCTAssertTrue(NewItemDefaults.MenuShows.pre.shows(post: false))
        XCTAssertFalse(NewItemDefaults.MenuShows.pre.shows(post: true))
        XCTAssertFalse(NewItemDefaults.MenuShows.none.shows(post: false))
    }
}
