import Security
import XCTest
@testable import Keyling

final class FillTests: XCTestCase {
    func testAndroidDeviceTable() {
        for ok in ["emulator-5554", "R58M123ABC", "0123456789ABCDEF", "127.0.0.1:5555"] {
            XCTAssertTrue(FillTools.isAndroidDevice(ok), ok)
        }
        for bad in ["10.0.0.5:5555", "evil.example.com:5555", "localhost:5555", "127.0.0.1", "-s x", "a b", "", "127.0.0.1:5555 x",
                    "emulator-5554;id", "127.0.0.2:5555"] {
            XCTAssertFalse(FillTools.isAndroidDevice(bad), bad)
        }
    }

    func testSimulatorTable() {
        XCTAssertTrue(FillTools.isSimulator("booted"))
        XCTAssertTrue(FillTools.isSimulator("8C7A1F5E-0B2D-4C31-9D6E-1234567890AB"))
        XCTAssertFalse(FillTools.isSimulator("--set"))
        XCTAssertFalse(FillTools.isSimulator("8C7A1F5E"))
    }

    func testEnvironmentIsMinimal() {
        XCTAssertEqual(FillTools.environment(home: "/Users/x"), ["PATH": "/usr/bin:/bin", "HOME": "/Users/x"])
        XCTAssertTrue(FillTools.xcrun.hasPrefix("/"))
        XCTAssertTrue(FillTools.adbCandidates.allSatisfy { $0.hasPrefix("/") })
    }

    func testStatusPathMustBeAFreshFileInTheStatusFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appendingPathComponent("keyling-\(UUID().uuidString)").path
        XCTAssertTrue(WebFillChecks.isValidStatusPath(good, folder: folder))
        let bad = [
            folder.appendingPathComponent("../keyling-\(UUID().uuidString)").path,
            folder.deletingLastPathComponent().appendingPathComponent("keyling-\(UUID().uuidString)").path,
            folder.appendingPathComponent("evil").path,
            "/Users/me/.zshrc",
            folder.path + "/sub/keyling-\(UUID().uuidString)",
        ]
        for path in bad { XCTAssertFalse(WebFillChecks.isValidStatusPath(path, folder: folder), path) }
        let link = folder.appendingPathComponent("keyling-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/tmp/x")
        XCTAssertFalse(WebFillChecks.isValidStatusPath(link.path, folder: folder))
    }

    func testRequirementsCompile() {
        for text in [WebFillChecks.firefoxRequirement, Callers.claudeRequirement, CodeHash.requirement(cdhash: String(repeating: "ab", count: 20) + "," + String(repeating: "cd", count: 20))] {
            var req: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &req), errSecSuccess, text)
        }
    }
}

final class FillToolSignatureTests: XCTestCase {
    func testAToolThatIsNotGoogleSignedNeverGetsTheInput() throws {
        XCTAssertThrowsError(try FillTools.run("/bin/cat", [], stdin: "secret", secret: "secret", requirement: FillTools.adbRequirement)) {
            XCTAssertFalse("\($0)".contains("secret\n"))
        }
        XCTAssertEqual(try FillTools.run("/bin/cat", [], stdin: "x", secret: nil, requirement: "anchor apple"), "x")
    }

    func testARefusedToolNeverRuns() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-refused-\(UUID().uuidString)").path
        XCTAssertThrowsError(try FillTools.run("/usr/bin/touch", [marker], stdin: "", secret: nil, requirement: FillTools.adbRequirement))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    func testTheRealAdbPassesIfInstalled() throws {
        guard let adb = try? FillTools.adb() else { throw XCTSkip("no adb here") }
        let out = try FillTools.run(adb, ["version"], stdin: "", secret: nil, requirement: FillTools.adbRequirement)
        XCTAssertTrue(out.contains("Android Debug Bridge"))
    }
}

final class FillPasteboardTests: XCTestCase {
    func testOnlyAPersonGetsAPasswordOnTheSimulatorPasteboard() {
        XCTAssertNil(FillTools.iosPasteboardRefusal(id: "demo", field: "password", caller: .human))
        XCTAssertNotNil(FillTools.iosPasteboardRefusal(id: "demo", field: "password", caller: .claudeCode))
        XCTAssertNotNil(FillTools.iosPasteboardRefusal(id: "demo", field: "password", caller: .unknown))
        XCTAssertNil(FillTools.iosPasteboardRefusal(id: "demo", field: "email", caller: .claudeCode), "the email is no secret")
    }

    func testClearLaterArgvNamesTheLoginNotAHashOfThePassword() {
        let argv = FillTools.clearLaterArguments(device: "booted", id: "demo")
        XCTAssertEqual(argv, [ChildProcess.ownExecutable, FillTools.clearLaterCommand, "booted", "demo"])
    }

    func testClearLaterRefusesBadArgumentsWithoutWaiting() {
        var asked = false
        for args in [["booted"], ["--set", "demo"], ["booted", ""], ["booted", "-x"], ["booted", "a\nb"]] {
            XCTAssertEqual(FillTools.clearLaterMain(args) { _ in asked = true; return nil }, 2, "\(args)")
        }
        XCTAssertFalse(asked)
    }

    func testPasteboardStateHoldsTheIdAndDropsTheOldHash() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = folder.appendingPathComponent("pasteboard-sha256")
        try Hex.sha256("hunter2").write(to: legacy, atomically: true, encoding: .utf8)
        let owner = folder.appendingPathComponent("pasteboard-login")

        try FillTools.rememberPasteboard(id: "demo", at: owner)
        XCTAssertEqual(try String(contentsOf: owner, encoding: .utf8), "demo")
        XCTAssertEqual(FillTools.pasteboardOwner(at: owner), "demo")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))

        FillTools.forgetPasteboard(at: owner)
        XCTAssertNil(FillTools.pasteboardOwner(at: owner))
    }
}
