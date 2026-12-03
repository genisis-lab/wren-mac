import Foundation
import XCTest
@testable import WrenKit

/// The web's one-key shortcuts, listed once each for the shortcuts sheet and the key handler.
final class ShortcutsTests: XCTestCase {
    func testEveryWebKeyIsListedOnce() {
        // Each row's keys as one string, which no other web row repeats.
        let combos = Shortcuts.web.map { $0.keys.joined(separator: " ") }
        XCTAssertEqual(Set(combos).count, combos.count)
        let expected = [
            "g then i", "g then s", "g then t", "g then d", "g then a", "g then b", "g then !", "/", "j / k", "o or Return",
            "c", "r", "a", "f", "e", "#", "!", "s", "x", "Shift + i", "Shift + u", "?",
        ]
        XCTAssertEqual(Set(combos), Set(expected))
        XCTAssertEqual(combos.count, expected.count)
    }

    func testGoKeysMatchTheirRows() {
        let goRows = Shortcuts.web.filter { $0.keys.first == "g" }
        XCTAssertEqual(Set(goRows.map { $0.keys.last! }), Set(Shortcuts.goTargets.keys))
        XCTAssertEqual(Shortcuts.goTargets["s"], "view:starred")
        XCTAssertEqual(Shortcuts.goTargets["a"], "view:all")
    }

    func testGroupsAndCaps() {
        XCTAssertEqual(Shortcuts.rows(in: .navigation).count + Shortcuts.rows(in: .actions).count, Shortcuts.web.count)
        XCTAssertEqual(Shortcuts.rows(in: .mac).count, Shortcuts.mac.count)
        XCTAssertEqual(Shortcuts.web.first { $0.title == "Open conversation" }?.caps, ["o", "Return"])
        XCTAssertEqual(Shortcuts.web.first { $0.title == "Mark as read" }?.caps, ["Shift", "i"])
    }

    func testModifiers() {
        XCTAssertTrue(Shortcuts.isOneKey(command: false, control: false, option: false))
        XCTAssertFalse(Shortcuts.isOneKey(command: true, control: false, option: false))
        XCTAssertFalse(Shortcuts.isOneKey(command: false, control: true, option: false))
        XCTAssertFalse(Shortcuts.isOneKey(command: false, control: false, option: true))
    }
}
