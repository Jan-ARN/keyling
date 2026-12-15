import XCTest
@testable import devlogin

final class CodeFoldersTests: XCTestCase {
    private let home = "/Users/me"

    func testEnvFilesAreGuardedInEveryCodeFolderOnly() {
        let folders = ["workspace", "code/src"]
        XCTAssertTrue(SecretReads.isDenied("/Users/me/workspace/app/.env", home: home, codeFolders: folders))
        XCTAssertTrue(SecretReads.isDenied("/Users/me/code/src/app/.env.local", home: home, codeFolders: folders))
        XCTAssertTrue(SecretReads.isDenied("/Users/me/Code/SRC/app/.ENV", home: home, codeFolders: folders), "APFS ignores case")
        XCTAssertFalse(SecretReads.isDenied("/Users/me/code/src/app/.env.example", home: home, codeFolders: folders))
        XCTAssertFalse(SecretReads.isDenied("/Users/me/code/app/.env", home: home, codeFolders: folders), "outside the folders")
        XCTAssertFalse(SecretReads.isDenied("/Users/me/workspace/app/.env", home: home, codeFolders: ["code/src"]))
    }

    func testFolderNamesStayPlain() throws {
        XCTAssertEqual(try CodeFolders.validated("code/src"), "code/src")
        XCTAssertEqual(try CodeFolders.validated("My Projects"), "My Projects")
        for bad in ["", "/abs", "a/../b", "a//b", "a/.", "x.*", "a|b", "(x)"] {
            XCTAssertThrowsError(try CodeFolders.validated(bad), bad)
        }
    }

    func testADamagedFileFallsBackToTheDefault() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(CodeFolders.fileName)
        XCTAssertEqual(CodeFolders.load(from: url), CodeFolders.defaultFolders, "missing")
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(CodeFolders.load(from: url), CodeFolders.defaultFolders, "broken")
        try Data(#"["../etc", ".*"]"#.utf8).write(to: url)
        XCTAssertEqual(CodeFolders.load(from: url), CodeFolders.defaultFolders, "nothing valid")
        try CodeFolders.save(["code", "work/repos"], to: url)
        XCTAssertEqual(CodeFolders.load(from: url), ["code", "work/repos"])
        XCTAssertThrowsError(try CodeFolders.save([], to: url))
    }

    func testClaudeProjectFolderNames() {
        XCTAssertEqual(CodeFolders.projectName("-Users-me-workspace-my-app", folders: ["workspace"]), "my-app")
        XCTAssertEqual(CodeFolders.projectName("-Users-me-code-src-tool", folders: ["workspace", "code/src"]), "tool")
        XCTAssertEqual(CodeFolders.projectName("-Users-me-elsewhere-thing", folders: ["workspace"]), "thing")
    }
}
