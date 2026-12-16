import XCTest
@testable import devlogin

final class HTTPHeadTests: XCTestCase {
    private func head(_ lines: [String]) -> [UInt8] {
        Array((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private func parse(_ lines: [String]) throws -> HTTPRequestHead {
        try HTTPHead.parse(head(lines))
    }

    private let ghGet = ["GET /user HTTP/1.1", "Host: api.github.com", "User-Agent: GitHub CLI 2.97.0",
                         "Authorization: token dlcap_x", "Accept-Encoding: gzip", "Connection: close"]

    func testParsesWhatGhSends() throws {
        let h = try parse(ghGet)
        XCTAssertEqual(h.method, "GET")
        XCTAssertEqual(h.host, "api.github.com")
        XCTAssertEqual(h.body, .none)
        XCTAssertEqual(h.header("authorization"), "token dlcap_x")
    }

    func testKeepsQueryOutOfPathChecks() throws {
        let h = try parse(["GET /search/issues?q=repo%3Aacme%2Fx+is:open HTTP/1.1", "Host: api.github.com"])
        XCTAssertEqual(h.path, "/search/issues")
    }

    func testRejectsSmuggling() {
        let cases: [[String]] = [
            ["POST /x HTTP/1.1", "Host: a", "Content-Length: 3", "Transfer-Encoding: chunked"],
            ["POST /x HTTP/1.1", "Host: a", "Content-Length: 3", "Content-Length: 3"],
            ["POST /x HTTP/1.1", "Host: a", "Transfer-Encoding: chunked, identity"],
            ["POST /x HTTP/1.1", "Host: a", "Transfer-Encoding: chunked", "Transfer-Encoding: chunked"],
            ["GET /x HTTP/1.1", "Host: a", "X-A: 1", " folded"],
            ["GET /x HTTP/1.1", "Host: a", "Host: b"],
            ["GET /x HTTP/1.1", "Host: a", "Upgrade: h2c"],
            ["GET /x HTTP/1.1", "Host: a", "Expect: 100-continue"],
            ["POST /x HTTP/1.1", "Host: a", "X-HTTP-Method-Override: DELETE"],
            ["POST /x HTTP/1.1", "Host: a", "X-Method-Override: DELETE"],
            ["POST /x HTTP/1.1", "Host: a", "Content-Encoding: gzip"],
            ["GET http://api.github.com/x HTTP/1.1", "Host: a"],
            ["CONNECT api.github.com:443 HTTP/1.1", "Host: a"],
            ["GET /x HTTP/1.0", "Host: a"],
            ["GET  /x HTTP/1.1", "Host: a"],
            ["GET /x HTTP/1.1"],
            ["GET /x HTTP/1.1", "Host: a b"],
            ["GET /x HTTP/1.1", "Host : a"],
            ["POST /x HTTP/1.1", "Host: a", "Content-Length: +3"],
        ]
        for c in cases {
            XCTAssertThrowsError(try parse(c), "\(c)")
        }
    }

    func testRejectsBareLineEndsAndControlBytes() {
        XCTAssertThrowsError(try HTTPHead.parse(Array("GET /x HTTP/1.1\nHost: a\r\n\r\n".utf8)))
        XCTAssertThrowsError(try HTTPHead.parse(Array("GET /x HTTP/1.1\r\nHost: a\rX: 1\r\n\r\n".utf8)))
        XCTAssertThrowsError(try HTTPHead.parse(Array("GET /x HTTP/1.1\r\nHost: a\r\nX: \u{1}\r\n\r\n".utf8)))
        XCTAssertThrowsError(try HTTPHead.parse(Array("GET /x HTTP/1.1\r\nHost: a\r\nX: ä\r\n\r\n".utf8)))
    }

    func testRejectsOversizedHead() throws {
        let filler = String(repeating: "a", count: HTTPHead.maxHeadBytes)
        XCTAssertThrowsError(try parse(["GET /x HTTP/1.1", "Host: a", "X: \(filler)"]))
        var reader = HTTPReader(BufferSource(bytes: head(["GET /x HTTP/1.1", "Host: a", "X: \(filler)"]), step: 4096))
        XCTAssertThrowsError(try reader.readHead())
    }

    func testHeadOfExactlyTheLimitPasses() throws {
        let base = head(["GET /x HTTP/1.1", "Host: a", "X: "])
        let pad = String(repeating: "a", count: HTTPHead.maxHeadBytes - base.count)
        let exact = head(["GET /x HTTP/1.1", "Host: a", "X: \(pad)"])
        XCTAssertEqual(exact.count, HTTPHead.maxHeadBytes)
        XCTAssertNoThrow(try HTTPHead.parse(exact))
        let over = head(["GET /x HTTP/1.1", "Host: a", "X: \(pad)a"])
        XCTAssertThrowsError(try HTTPHead.parse(over))
    }

    func testRejectsEncodedAndDotPaths() {
        let paths = ["/repos/a/b/git/refs%2Fheads", "/repos/a/b/git/refs%2fheads", "/repos/a/%2E%2E/x", "/repos/a/%2e",
                     "/a%5Cb", "/a\\b", "//repos", "/a/./b", "/a/../b", "/a/.", "/a/..", "/a#frag",
                     "/rep%6Fs/a/b", "/a%zz", "/a%4", "/authorization%73"]
        for p in paths {
            XCTAssertThrowsError(try HTTPHead.checkPath(p), p)
        }
        XCTAssertNoThrow(try HTTPHead.checkPath("/repos/a/b/labels/good%20first%20issue"))
    }

    func testEncodedSlashOnlyInBranchAndLabelNames() {
        for p in ["/repos/a/b/git/refs/heads/feature%2Fx", "/repos/a/b/git/refs/heads/me%2Fv1.2%2Ffix",
                  "/repos/a/b/labels/area%2Fui", "/repos/acme/web-app/issues/12/labels/area%2fui",
                  "/repos/acme/cli/git/ref/tags%2F0.7.0", "/repos/a/b/git/matching-refs/heads%2Fme"] {
            XCTAssertNoThrow(try HTTPHead.checkPath(p), p)
        }
        for p in ["/repos/a/b/git/refs/heads/x%2F..%2F..%2Fcontents", "/repos/a/b/git/refs/heads/%2F", "/repos/a/b/git/refs/heads/a%2F%2Fb",
                  "/repos/a/b/git/refs/heads/a%2F.", "/repos/a%2Fb/c/labels/x", "/repos/a/b%2Fc/labels/x",
                  "/repos/a/b/git/refs/tags/v%2F1", "/repos/a/b/contents/x%2Fy", "/repos/a/b/labels/x%2Fy/z",
                  "/repos/a/b/issues/x/labels/a%2Fb", "/repos/a/b/git/refs/heads/a%2Fb%2E",
                  "/repos/a/b/git/ref/tags%2F..%2Fx", "/repos/a/b/git/ref/tags%2F0.7.0/x"] {
            XCTAssertThrowsError(try HTTPHead.checkPath(p), p)
        }
    }

    func testRewriteHasExactlyOneAuthorization() throws {
        let h = try parse(["POST /repos/a/b/issues HTTP/1.1", "Host: api.github.com", "aUtHoRiZaTiOn: token dlcap_x",
                           "Proxy-Authorization: x", "proxy-connection: keep-alive", "Keep-Alive: 5",
                           "Connection: keep-alive", "Content-Length: 2"])
        let out = String(decoding: HTTPHead.upstreamHead(h, authorization: "token REAL", bodyLength: 2), as: UTF8.self)
        let lines = out.components(separatedBy: "\r\n").map { $0.lowercased() }
        XCTAssertEqual(lines.filter { $0.hasPrefix("authorization:") }, ["authorization: token real"])
        XCTAssertFalse(lines.contains { $0.hasPrefix("proxy-") || $0.hasPrefix("keep-alive") })
        XCTAssertEqual(lines.filter { $0.hasPrefix("connection:") }, ["connection: close"])
        XCTAssertEqual(lines.filter { $0.hasPrefix("content-length:") }, ["content-length: 2"])
        XCTAssertTrue(out.hasSuffix("\r\n\r\n"))
    }

    func testPassHostGetsNoAuthorization() throws {
        let h = try parse(["GET /x HTTP/1.1", "Host: codeload.github.com", "Authorization: token dlcap_x"])
        let out = String(decoding: HTTPHead.upstreamHead(h, authorization: nil, bodyLength: 0), as: UTF8.self)
        XCTAssertFalse(out.lowercased().contains("authorization"))
    }

    func testChunkedRoundTripsToContentLength() throws {
        let raw = head(["PATCH /repos/a/b/issues/1 HTTP/1.1", "Host: api.github.com", "Transfer-Encoding: chunked"])
            + Array("8\r\n{\"a\":1}\n\r\n3\r\nabc\r\n0\r\n\r\n".utf8)
        var reader = HTTPReader(BufferSource(bytes: raw))
        let h = try HTTPHead.parse(reader.readHead())
        XCTAssertEqual(h.body, .chunked)
        let body = try reader.readBody(h.body, cap: 1024)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "{\"a\":1}\nabc")
        let out = String(decoding: HTTPHead.upstreamHead(h, authorization: nil, bodyLength: body.count), as: UTF8.self)
        XCTAssertTrue(out.contains("Content-Length: 11\r\n"))
        XCTAssertFalse(out.lowercased().contains("transfer-encoding"))
    }

    func testStrictChunkedRejects() {
        let bodies = ["5;ext=1\r\nhello\r\n0\r\n\r\n", "5\r\nhello\r\n0\r\nX-Trailer: 1\r\n\r\n", "5\r\nhelloX\r\n0\r\n\r\n",
                      "-5\r\nhello\r\n0\r\n\r\n", "5\nhello\r\n0\r\n\r\n", "5\r\nhel"]
        for b in bodies {
            var reader = HTTPReader(BufferSource(bytes: Array(b.utf8)))
            XCTAssertThrowsError(try reader.readChunked(cap: 1024), b)
        }
    }

    func testOversizedChunkedBodyIsRejected() {
        var reader = HTTPReader(BufferSource(bytes: Array("400\r\n".utf8) + Array(repeating: 65, count: 1024) + Array("\r\n0\r\n\r\n".utf8)))
        XCTAssertThrowsError(try reader.readChunked(cap: 1000))
    }

    func testContentLengthBodyIsSplicedExactly() throws {
        var reader = HTTPReader(BufferSource(bytes: Array("abcdefGET /next".utf8)))
        XCTAssertEqual(try reader.readBody(.length(6), cap: 100), Array("abcdef".utf8))
        var short = HTTPReader(BufferSource(bytes: Array("abc".utf8)))
        XCTAssertThrowsError(try short.readBody(.length(6), cap: 100))
    }

    func testResponseDropsSetCookie() {
        let raw = Array("HTTP/1.1 200 OK\r\nSet-Cookie: a=b\r\nset-cookie: c=d\r\nX: 1\r\n\r\n".utf8)
        let out = String(decoding: HTTPHead.clientResponseHead(raw), as: UTF8.self)
        XCTAssertEqual(out, "HTTP/1.1 200 OK\r\nX: 1\r\n\r\n")
    }
}

final class SpliceTests: XCTestCase {
    private struct Reset: Error {}

    private func run(_ chunks: [Result<Data?, Error>]) -> (output: Data, status: Int, error: Error?) {
        var queue = chunks
        var output = Data()
        var status = 0
        do {
            try Proxy.splice(from: { try queue.removeFirst().get() }, to: { output += $0 }, status: &status)
            return (output, status, nil)
        } catch {
            return (output, status, error)
        }
    }

    func testErrorAfterTheHeadEndsTheStreamWithUpstreamStatus() {
        let r = run([.success(Data("HTTP/1.1 200 OK\r\nSet-Cookie: a=b\r\nX: y\r\n\r\n{\"a\"".utf8)),
                     .success(Data(":1}".utf8)), .failure(Reset())])
        XCTAssertNil(r.error)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(String(decoding: r.output, as: UTF8.self), "HTTP/1.1 200 OK\r\nX: y\r\n\r\n{\"a\":1}")
    }

    func testErrorBeforeTheHeadIsAnUpstreamFailure() {
        let r = run([.success(Data("HTTP/1.1 2".utf8)), .failure(Reset())])
        XCTAssertNotNil(r.error)
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.output.isEmpty)
    }

    func testCleanClose() {
        let r = run([.success(Data("HTTP/1.1 404 Not Found\r\n\r\n".utf8)), .success(nil)])
        XCTAssertNil(r.error)
        XCTAssertEqual(r.status, 404)
    }
}

final class ProxyLogTests: XCTestCase {
    func testRotatesAndTailsOnlyTheEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("proxy.log").path
        let line = ProxyLog.Line(pid: 1, caller: "human", method: "GET", path: "/user", status: 200, rule: "read")
        for _ in 0..<100_000 where !FileManager.default.fileExists(atPath: path + ".1") { ProxyLog.write(line, to: path) }
        ProxyLog.write(ProxyLog.Line(pid: 2, caller: "human", method: "GET", path: "/last", status: 200, rule: "read"), to: path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + ".1"))
        XCTAssertEqual(ProxyLog.tail(1, path: path).first?.contains("/last"), true)
        let tail = ProxyLog.tail(10_000, maxBytes: 4096, path: path + ".1")
        XCTAssertLessThan(tail.joined().utf8.count, 4096)
        XCTAssertTrue(tail.allSatisfy { $0.contains("pid=1") }, "no cut-off first line")
    }

    /// Servers that strip matrix parameters would route these past the policy (`users;x` as
    /// `users`, `..;` as `..`).
    func testRejectsMatrixParameters() {
        for p in ["/api/users;x/5", "/api/orders/..;/users", "/api/sso;/x", "/api/users/1/password;x", "/a;"] {
            XCTAssertThrowsError(try HTTPHead.checkPath(p), p)
        }
        XCTAssertNoThrow(try HTTPHead.checkPath("/repos/a/b/labels/a%3Bb"), "gh sends ; encoded")
    }

    func testForwardingAndOverrideHeadersNeverGoUpstream() throws {
        let raw = "GET /api/x HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 1.2.3.4\r\nForwarded: for=1.2.3.4\r\n"
            + "X-Original-URL: /api/admin\r\nX-HTTP-Method: DELETE\r\nX-Real-IP: 1.2.3.4\r\nAccept: */*\r\n\r\n"
        let h = try HTTPHead.parse(Array(raw.utf8), loopbackHost: true)
        let out = String(decoding: HTTPHead.upstreamHead(h, authorization: nil, bodyLength: 0), as: UTF8.self).lowercased()
        for name in ["x-forwarded-for", "forwarded:", "x-original-url", "x-http-method", "x-real-ip"] {
            XCTAssertFalse(out.contains(name), name)
        }
        XCTAssertTrue(out.contains("accept: */*"))
    }
}

/// Hands out at most `step` bytes per read, so the reader's buffering is exercised.
struct BufferSource: ByteSource {
    var bytes: [UInt8]
    var step: Int = 7

    mutating func read(max: Int) throws -> [UInt8] {
        let n = min(max, step, bytes.count)
        defer { bytes.removeFirst(n) }
        return Array(bytes.prefix(n))
    }
}
