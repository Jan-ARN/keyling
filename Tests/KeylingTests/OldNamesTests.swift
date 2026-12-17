import XCTest
@testable import Keyling

final class OldNamesTests: XCTestCase {
    /// New items say Keyling in Keychain Access; the services, which stored items are found by, keep the old name.
    func testNewKeychainItemsAreLabelledKeyling() {
        XCTAssertEqual(KeychainRecordStore.label("gh"), "Keyling secret: gh")
        XCTAssertEqual(Keychain.accountDescription, "Keyling account")
        XCTAssertEqual(Keychain.service, "dev-login")
        XCTAssertEqual(Secrets.service, "dev-login-secret")
    }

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

    private func makeOldFolder(in root: URL) throws -> URL {
        let old = root.appendingPathComponent("DevLogin")
        try FileManager.default.createDirectory(at: old.appendingPathComponent("gh"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try "lazy\n".write(to: old.appendingPathComponent("lazy-unlock"), atomically: false, encoding: .utf8)
        try "http_unix_socket: \(old.path)/gh.sock\n".write(to: old.appendingPathComponent("gh/config.yml"), atomically: false, encoding: .utf8)
        return old
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testOldSupportFolderMovesWholeAndGhFollows() throws {
        let root = try temporaryRoot()
        let old = try makeOldFolder(in: root), new = root.appendingPathComponent("Keyling")
        XCTAssertEqual(Support.moveOldFolder(from: old, to: new), new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("lazy-unlock"), encoding: .utf8), "lazy\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: new.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("gh/config.yml"), encoding: .utf8),
                       "http_unix_socket: \(new.path)/gh.sock\n")
        XCTAssertEqual(Support.moveOldFolder(from: old, to: new), new)
    }

    func testExistingNewSupportFolderWinsAndTheOldOneStays() throws {
        let root = try temporaryRoot()
        let old = try makeOldFolder(in: root), new = root.appendingPathComponent("Keyling")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        XCTAssertEqual(Support.moveOldFolder(from: old, to: new), new)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("lazy-unlock").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("lazy-unlock").path))
    }

    func testLinkedOldSupportFolderIsIgnored() throws {
        let root = try temporaryRoot()
        let target = try makeOldFolder(in: root.appendingPathComponent("elsewhere"))
        let old = root.appendingPathComponent("DevLogin"), new = root.appendingPathComponent("Keyling")
        try FileManager.default.createSymbolicLink(at: old, withDestinationURL: target)
        XCTAssertEqual(Support.moveOldFolder(from: old, to: new), new)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
    }

    func testLinkUnderTheNewNameIsNotTakenOver() throws {
        let root = try temporaryRoot()
        let old = try makeOldFolder(in: root), new = root.appendingPathComponent("Keyling")
        let planted = root.appendingPathComponent("planted")
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: new, withDestinationURL: planted)
        XCTAssertEqual(Support.moveOldFolder(from: old, to: new), old)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("lazy-unlock").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: planted.appendingPathComponent("lazy-unlock").path))
    }

    func testSupportFolderThatCannotMoveIsUsedWhereItIs() throws {
        let root = try temporaryRoot()
        let old = try makeOldFolder(in: root)
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0o500)
        defer { chmod(locked.path, 0o700) }
        XCTAssertEqual(Support.moveOldFolder(from: old, to: locked.appendingPathComponent("Keyling")), old)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("lazy-unlock").path))
    }

    func testOtherSupportName() {
        let base = "/Users/me/Library/Application Support/"
        XCTAssertEqual(Support.otherName(of: base + "Keyling"), base + "DevLogin")
        XCTAssertEqual(Support.otherName(of: base + "DevLogin-Debug"), base + "Keyling-Debug")
        XCTAssertNil(Support.otherName(of: "/tmp/it/support"))
    }
}
