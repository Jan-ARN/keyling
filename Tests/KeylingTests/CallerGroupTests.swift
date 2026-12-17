import XCTest
@testable import Keyling

/// Who calls: caller groups and names, and the retired unlock-use check.
final class CallerGroupTests: XCTestCase {
    private typealias L = Callers.Link

    func testGroupIsTheTopAppAndTheImmediateProgram() {
        let zsh = L(name: "zsh", verified: true)
        let claude = Callers.group(chain: [zsh, .claudeCode], claudePid: 7, outermost: (100, "ghostty"))
        XCTAssertEqual(claude, Callers.group(chain: [zsh, .claudeCode, L(name: "ghostty", verified: true)], claudePid: 7, outermost: (100, "ghostty")))
        XCTAssertNotEqual(claude, Callers.group(chain: [zsh, .claudeCode], claudePid: 8, outermost: (100, "ghostty")), "another session")
        XCTAssertNotEqual(claude, Callers.group(chain: [L(name: "python3", verified: true), zsh, .claudeCode], claudePid: 7, outermost: (100, "ghostty")))
        let terminal = Callers.group(chain: [zsh, L(name: "login", verified: true)], claudePid: nil, outermost: (100, "ghostty"))
        XCTAssertNotEqual(terminal, Callers.group(chain: [L(name: "zsh", verified: false)], claudePid: nil, outermost: (100, "ghostty")),
                          "an unverified program named like a trusted one is another caller")
    }

    func testUsedByNamesTheProgramAndWhoStartedIt() {
        XCTAssertEqual(Callers.usedBy([L(name: "python3", verified: true), L(name: "node", verified: true), L(name: "zsh", verified: true),
                                       L(name: "Ghostty", verified: true)]),
                       "python3 (started by node ← zsh ← Ghostty)")
        XCTAssertEqual(Callers.usedBy([L(name: "zsh", verified: true)]), "zsh")
        XCTAssertEqual(Callers.usedBy([]), "unknown")
    }

    func testUnlockUseIsRetired() {
        XCTAssertFalse(WatchSettings().isOn(.unlockUse))
        XCTAssertFalse(WatchDetector.allCases.contains(.unlockUse))
    }

    /// A settings file that switched retired checks off still decodes, and keeps the others off.
    func testOldSettingsStillDecode() throws {
        let settings = try JSONDecoder().decode(WatchSettings.self, from: Data(#"{"off": ["unlockUse", "plaintextKeys", "keychain"]}"#.utf8))
        XCTAssertFalse(settings.isOn(.keychain))
        XCTAssertTrue(settings.isOn(.cookies))
        XCTAssertFalse(WatchDetector.allCases.contains(.plaintextKeys))
    }
}
