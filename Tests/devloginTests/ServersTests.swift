import XCTest
@testable import devlogin

final class ServersTests: XCTestCase {
    func testOldSingleServerStillDecodes() throws {
        let old = #"{"email": "a@b.c", "environment": "dev", "server": " team.example.com ", "agentAllowed": true}"#
        XCTAssertEqual(try JSONDecoder().decode(AccountMeta.self, from: Data(old.utf8)).servers, ["team.example.com"])
        let none = #"{"email": "a@b.c", "server": ""}"#
        XCTAssertEqual(try JSONDecoder().decode(AccountMeta.self, from: Data(none.utf8)).servers, [])
    }

    func testListRoundTripsAndKeepsTheFirstForOlderBuilds() throws {
        var meta = AccountMeta()
        meta.servers = ["team.example.com", "api.example.dev"]
        let data = try JSONEncoder().encode(meta)
        XCTAssertEqual(try JSONDecoder().decode(AccountMeta.self, from: data).servers, meta.servers)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(json["server"] as? String, "team.example.com")
    }

    func testTypedAndPastedListsSplit() {
        XCTAssertEqual(AccountMeta.splitServers("team.example.com, app.example.dev\nteam.example.com  "), ["team.example.com", "app.example.dev"])
        XCTAssertEqual(AccountMeta.splitServers(" , "), [])
    }

    func testWebFillAcceptsAnyListedHostButNotLookAlikes() {
        let hosts = ["team.example.com", "localhost"].compactMap(WebFill.expectedHost)
        XCTAssertTrue(WebFillChecks.hostMatches("team.example.com", hosts))
        XCTAssertTrue(WebFillChecks.hostMatches("LOCALHOST", hosts))
        XCTAssertTrue(WebFillChecks.hostMatches("eu.team.example.com", hosts))
        XCTAssertFalse(WebFillChecks.hostMatches("evil-team.example.com", hosts))
        XCTAssertFalse(WebFillChecks.hostMatches("example.com", hosts))
        XCTAssertEqual(WebFill.expectedHost("https://team.example.com/login"), "team.example.com")
    }
}
