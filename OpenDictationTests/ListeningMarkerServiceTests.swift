import XCTest
@testable import OpenDictation

@MainActor
final class ListeningMarkerServiceTests: XCTestCase {

    private var system: FakeMarkerSystem!
    private var sut: ListeningMarkerService!

    override func setUp() async throws {
        try await super.setUp()
        system = FakeMarkerSystem()
        sut = ListeningMarkerService(system: system)
    }

    func testInsertTypesMarker() {
        sut.insert()

        XCTAssertEqual(system.typed, ["👂"])
    }

    func testInsertSkipsWithoutFocusedElement() {
        system.focused = nil

        sut.insert()

        XCTAssertTrue(system.typed.isEmpty)
    }

    func testRemoveDeletesWhenMarkerBeforeCaret() {
        sut.insert()
        system.textBeforeCaret = "👂"

        let removed = sut.remove()

        XCTAssertTrue(removed)
        XCTAssertEqual(system.backspaceCount, 1)
    }

    func testRemoveLeavesMarkerWhenCursorMoved() {
        sut.insert()
        system.textBeforeCaret = "ab"

        let removed = sut.remove()

        XCTAssertFalse(removed)
        XCTAssertEqual(system.backspaceCount, 0)
    }

    func testRemoveLeavesMarkerWhenFocusChanged() {
        sut.insert()
        system.focused = NSObject()
        system.textBeforeCaret = "👂"

        let removed = sut.remove()

        XCTAssertFalse(removed)
        XCTAssertEqual(system.backspaceCount, 0)
    }

    func testRemoveLeavesMarkerWhenTextUnreadable() {
        sut.insert()
        system.textBeforeCaret = nil

        let removed = sut.remove()

        XCTAssertFalse(removed)
        XCTAssertEqual(system.backspaceCount, 0)
    }

    func testRemoveIsNoOpWithoutInsert() {
        system.textBeforeCaret = "👂"

        let removed = sut.remove()

        XCTAssertFalse(removed)
        XCTAssertEqual(system.backspaceCount, 0)
    }

    func testSecondRemoveIsNoOp() {
        sut.insert()
        system.textBeforeCaret = "👂"
        sut.remove()

        let removedAgain = sut.remove()

        XCTAssertFalse(removedAgain)
        XCTAssertEqual(system.backspaceCount, 1)
    }
}

private final class FakeMarkerSystem: ListeningMarkerSystem {
    var focused: AnyObject? = NSObject()
    var textBeforeCaret: String?
    var typed: [String] = []
    var backspaceCount = 0

    func focusedElement() -> AnyObject? {
        focused
    }

    func textBeforeCaret(utf16Count: Int, in element: AnyObject) -> String? {
        textBeforeCaret
    }

    func type(_ text: String, in element: AnyObject) -> Bool {
        typed.append(text)
        return true
    }

    func pressBackspace(in element: AnyObject) -> Bool {
        backspaceCount += 1
        return true
    }
}
