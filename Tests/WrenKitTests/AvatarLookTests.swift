import XCTest
@testable import WrenKit

final class AvatarLookTests: XCTestCase {
    func testInitialsAsOnTheWeb() {
        XCTAssertEqual(AvatarLook.initials("Ada Lovelace"), "AL")
        XCTAssertEqual(AvatarLook.initials("ada"), "A")
        XCTAssertEqual(AvatarLook.initials("Ada B. Lovelace"), "AL")
        XCTAssertEqual(AvatarLook.initials("ada@wren.test"), "A")
        XCTAssertEqual(AvatarLook.initials("@odd"), "@")
        XCTAssertEqual(AvatarLook.initials(""), "?")
    }

    func testColourIsStableAndCaseInsensitive() {
        // "a" is 97; 97 % 12 = 1.
        XCTAssertEqual(AvatarLook.color(for: "a"), 0xd93025)
        XCTAssertEqual(AvatarLook.color(for: "Ada@Wren.test"), AvatarLook.color(for: "ada@wren.test"))
    }
}
