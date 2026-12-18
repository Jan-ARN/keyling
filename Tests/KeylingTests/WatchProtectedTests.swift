@testable import Keyling
import XCTest

final class WatchProtectedTests: XCTestCase {
    private let armed = WatchDecoys.armedAccessTime

    func testOnlyAReadAfterArmingIsAnOpen() {
        let base = WatchProtected.Seen(inode: 1, size: 10, modified: 2_000_000_000, accessed: armed)
        XCTAssertNil(WatchProtected.compare(nil, base), "the first look is the baseline")
        XCTAssertNil(WatchProtected.compare(base, base))
        var read = base
        read.accessed = 2_000_000_100
        XCTAssertEqual(WatchProtected.compare(base, read), .opened)
        XCTAssertNil(WatchProtected.compare(read, read), "a file Keyling couldn't re-arm reports once")
        var written = base
        written.modified += 1
        XCTAssertEqual(WatchProtected.compare(base, written), .changed)
        var replaced = base
        replaced.inode = 2
        XCTAssertEqual(WatchProtected.compare(base, replaced), .changed, "an editor that renames a new copy over it")
        XCTAssertEqual(WatchProtected.compare(base, nil), .removed)
    }

    func testArmingAFileLetsAReadShow() throws {
        let file = Home.temporary.appendingPathComponent("watch-protected-\(UUID().uuidString)").path
        try "secret".write(toFile: file, atomically: false, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: file) }
        XCTAssertTrue(WatchProtected.isFile(file))
        XCTAssertFalse(WatchProtected.isFile(Home.temporary.path))
        XCTAssertTrue(WatchDecoys.arm(file))
        let before = WatchProtected.seen(file)
        XCTAssertEqual(before?.accessed, armed)
        _ = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertEqual(WatchProtected.compare(before, WatchProtected.seen(file)), .opened)
    }

    func testTitles() {
        XCTAssertEqual(WatchProtected.title(.opened, path: "/h/notes/plan.md", home: "/h", by: "curl"), "curl opened ~/notes/plan.md")
        XCTAssertEqual(WatchProtected.title(.opened, path: "/h/a", home: "/h", by: nil), "A program opened ~/a")
        XCTAssertEqual(WatchProtected.title(.removed, path: "/h/a", home: "/h", by: nil), "~/a was deleted or moved")
    }
}
