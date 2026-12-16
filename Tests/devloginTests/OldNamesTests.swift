import XCTest
@testable import devlogin

final class OldNamesTests: XCTestCase {
    func testNewEnvNameWinsAndOldOneStillWorks() {
        XCTAssertEqual(KeylingEnv.value("NO_PROMPT", in: ["DEVLOGIN_NO_PROMPT": "1"]), "1")
        XCTAssertEqual(KeylingEnv.value("NO_PROMPT", in: ["KEYLING_NO_PROMPT": "0", "DEVLOGIN_NO_PROMPT": "1"]), "0")
        XCTAssertNil(KeylingEnv.value("NO_PROMPT", in: ["NO_PROMPT": "1"]))
        XCTAssertTrue(KeylingEnv.isOwn("KEYLING_DEBUG_UPSTREAM", startingWith: "DEBUG_"))
        XCTAssertTrue(KeylingEnv.isOwn("DEVLOGIN_DEBUG_UPSTREAM", startingWith: "DEBUG_"))
        XCTAssertFalse(KeylingEnv.isOwn("KEYLING_RENDER", startingWith: "DEBUG_"))
    }

    func testOldLogsMoveOnceWithoutFollowingLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("logs-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("DevLogin"), new = root.appendingPathComponent("Keyling")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try "old secrets\n".write(to: old.appendingPathComponent("secrets.log"), atomically: false, encoding: .utf8)
        chmod(old.appendingPathComponent("secrets.log").path, 0o600)
        try "old update\n".write(to: old.appendingPathComponent("update.log"), atomically: false, encoding: .utf8)
        try "new update\n".write(to: new.appendingPathComponent("update.log"), atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: old.appendingPathComponent("link.log"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))

        LogFolder.moveOldLogs(from: old, to: new)

        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("secrets.log"), encoding: .utf8), "old secrets\n")
        XCTAssertEqual(try fm.attributesOfItem(atPath: new.appendingPathComponent("secrets.log").path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: new.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("update.log"), encoding: .utf8), "new update\n")
        XCTAssertEqual(try String(contentsOf: old.appendingPathComponent("update.log"), encoding: .utf8), "old update\n")
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: old.appendingPathComponent("link.log").path))
        XCTAssertFalse(fm.fileExists(atPath: new.appendingPathComponent("link.log").path))
    }

    func testOldLogFolderGoesWhenEmptyAndALinkedFolderIsLeftAlone() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("logs-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("DevLogin"), new = root.appendingPathComponent("Keyling")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try "x\n".write(to: old.appendingPathComponent("secrets.log"), atomically: false, encoding: .utf8)
        LogFolder.moveOldLogs(from: old, to: new)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertTrue(fm.fileExists(atPath: new.appendingPathComponent("secrets.log").path))

        let target = root.appendingPathComponent("elsewhere"), linked = root.appendingPathComponent("Linked")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try "y\n".write(to: target.appendingPathComponent("secrets.log"), atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: linked, withDestinationURL: target)
        let other = root.appendingPathComponent("Other")
        LogFolder.moveOldLogs(from: linked, to: other)
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("secrets.log").path))
        XCTAssertFalse(fm.fileExists(atPath: other.path))
    }
}
