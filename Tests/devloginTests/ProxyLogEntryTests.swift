@testable import devlogin
import XCTest

final class ProxyLogEntryTests: XCTestCase {
    private let tagged = "2026-11-06T00:27:06Z  pid=68100  human  POST  /graphql  200  graphql-read  profile=gh  id=gh"
    private let old = "2026-11-06T00:27:06Z  pid=68100  human  POST  /graphql  200  graphql-read"

    func testParsesTaggedLine() {
        let e = ProxyLogEntry.parse(tagged)
        XCTAssertEqual(e?.method, "POST")
        XCTAssertEqual(e?.path, "/graphql")
        XCTAssertEqual(e?.status, 200)
        XCTAssertEqual(e?.rule, "graphql-read")
        XCTAssertEqual(e?.profile, "gh")
        XCTAssertEqual(e?.id, "gh")
    }

    func testOldLineHasNoTags() {
        let e = ProxyLogEntry.parse(old)
        XCTAssertNotNil(e)
        XCTAssertNil(e?.id)
        XCTAssertNil(e?.profile)
        XCTAssertNil(ProxyLogEntry.parse("garbage"))
    }

    func testRefusalBeforeIdentifyHasProfileButNoID() {
        let e = ProxyLogEntry.parse("2026-11-06T00:27:06Z  pid=0  -  -  -  403  no-session  profile=shopapi  id=-")
        XCTAssertEqual(e?.profile, "shopapi")
        XCTAssertNil(e?.id)
        XCTAssertEqual(e?.refused, true)
    }

    func testPathCannotPoseAsTag() {
        let e = ProxyLogEntry.parse("2026-11-06T00:27:06Z  pid=1  human  GET  id=gh  200  read")
        XCTAssertNil(e?.id)
    }

    func testWrittenLineRoundTrips() throws {
        let path = NSTemporaryDirectory() + "proxylog-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: path) }
        ProxyLog.write(ProxyLog.Line(pid: 7, caller: "claude-code", method: "GET", path: "/user", status: 200, rule: "read",
                                     profile: "gh", id: "gh"), to: path)
        let e = try XCTUnwrap(ProxyLog.tail(1, path: path).first.flatMap(ProxyLogEntry.parse))
        XCTAssertEqual(e.id, "gh")
        XCTAssertEqual(e.caller, "claude-code")
        // The Security screen's parser still reads the longer line.
        XCTAssertEqual(ActivityLog.parseProxyLine(ProxyLog.tail(1, path: path)[0], index: 0)?.title, "GET /user")
    }

    func testRunsCollapseOnlyIdenticalNeighbours() {
        func line(_ method: String, _ path: String, _ status: Int, _ rule: String, id: String = "gh") -> String {
            "2026-11-06T00:27:06Z  pid=1  human  \(method)  \(path)  \(status)  \(rule)  profile=gh  id=\(id)"
        }
        // Oldest first, as in the file.
        let lines = [
            old,
            line("POST", "/graphql", 200, "graphql-read"),
            line("POST", "/graphql", 200, "graphql-read"),
            line("POST", "/graphql", 403, "graphql-write"),
            line("POST", "/graphql", 200, "graphql-read"),
            line("GET", "/user", 200, "read", id: "other"),
            line("POST", "/graphql", 200, "graphql-read"),
        ]
        let (runs, untagged) = ProxyLogDigest.runs(lines: lines, secretID: "gh", limit: 10)
        XCTAssertEqual(untagged, 1)
        XCTAssertEqual(runs.map(\.count), [2, 1, 2])
        XCTAssertEqual(runs.map(\.entry.status), [200, 403, 200])
        XCTAssertEqual(ProxyLogDigest.runs(lines: lines, secretID: "gh", limit: 1).runs.count, 1)
    }
}
