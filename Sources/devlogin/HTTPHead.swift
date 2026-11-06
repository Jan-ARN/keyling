import Foundation

/// A strict HTTP/1.1 request head as gh sends it over the proxy socket. Anything unusual is
/// rejected rather than normalized, so the bytes the policy checks are the bytes forwarded.
struct HTTPRequestHead: Equatable {
    enum Body: Equatable { case none, length(Int), chunked }

    var method: String
    /// Origin-form target exactly as received, path plus optional query.
    var target: String
    var headers: [(name: String, value: String)]
    var host: String
    var body: Body

    var path: String { String(target.prefix { $0 != "?" }) }

    /// The query without `?`, or nil when the target has none.
    var query: String? {
        guard let mark = target.firstIndex(of: "?") else { return nil }
        return String(target[target.index(after: mark)...])
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }

    static func == (a: Self, b: Self) -> Bool {
        a.method == b.method && a.target == b.target && a.host == b.host && a.body == b.body
            && a.headers.map { "\($0.name):\($0.value)" } == b.headers.map { "\($0.name):\($0.value)" }
    }
}

struct HTTPReject: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

enum HTTPHead {
    static let maxHeadBytes = 32 * 1024
    static let methods: Set = ["GET", "HEAD", "POST", "PATCH", "PUT", "DELETE"]
    private static let uniqueHeaders: Set = ["host", "content-length", "authorization", "transfer-encoding"]
    private static let refusedHeaders: Set = ["upgrade", "expect", "content-encoding"]
    /// Never forwarded: hop-by-hop headers, credentials from the client, and framing we recompute.
    private static let droppedHeaders: Set = ["authorization", "connection", "keep-alive", "te", "trailer",
                                              "transfer-encoding", "content-length", "host",
                                              "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "forwarded",
                                              "x-original-url", "x-rewrite-url", "x-http-method", "x-real-ip"]

    /// Parses a head that ends with CRLF CRLF (included in `bytes`). `loopbackHost`: the Host
    /// must name this Mac literally (`localhost`, `127.0.0.1` or `[::1]`, any port), for
    /// profiles whose upstream is fixed and whose clients talk to a local socket or port.
    static func parse(_ bytes: [UInt8], loopbackHost: Bool = false) throws -> HTTPRequestHead {
        guard bytes.count <= maxHeadBytes else { throw HTTPReject("head too large") }
        guard bytes.count >= 4, Array(bytes.suffix(4)) == [13, 10, 13, 10] else { throw HTTPReject("head not terminated") }
        try checkBytes(bytes)
        let text = String(decoding: bytes.dropLast(4), as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        let (method, target) = try requestLine(lines[0])

        var headers: [(name: String, value: String)] = []
        var seen: Set<String> = []
        for line in lines.dropFirst() {
            let (name, value) = try headerLine(line)
            let lower = name.lowercased()
            if uniqueHeaders.contains(lower) {
                guard seen.insert(lower).inserted else { throw HTTPReject("duplicate \(name)") }
            }
            if refusedHeaders.contains(lower) || lower.hasSuffix("-method-override") {
                throw HTTPReject("header \(name) not allowed")
            }
            headers.append((name, value))
        }
        guard let host = headers.first(where: { $0.name.lowercased() == "host" })?.value,
              loopbackHost ? isLoopbackHost(host) : isHostName(host)
        else { throw HTTPReject(loopbackHost ? "Host must be localhost or 127.0.0.1" : "missing or invalid Host") }
        let head = HTTPRequestHead(method: method, target: target, headers: headers, host: host.lowercased(),
                                   body: try bodyFraming(headers))
        try checkPath(head.path)
        return head
    }

    // MARK: Lexical checks

    /// Printable ASCII only; CR only as part of CRLF, LF only after CR; tab only inside values.
    private static func checkBytes(_ bytes: [UInt8]) throws {
        for (i, b) in bytes.enumerated() {
            switch b {
            case 13: guard i + 1 < bytes.count, bytes[i + 1] == 10 else { throw HTTPReject("bare CR") }
            case 10: guard i > 0, bytes[i - 1] == 13 else { throw HTTPReject("bare LF") }
            case 9, 0x20...0x7E: continue
            default: throw HTTPReject("control or non-ASCII byte")
            }
        }
    }

    private static func requestLine(_ line: String) throws -> (String, String) {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw HTTPReject("bad request line") }
        guard methods.contains(parts[0]) else { throw HTTPReject("method \(parts[0]) not allowed") }
        guard parts[1].hasPrefix("/"), !parts[1].contains("\t") else { throw HTTPReject("only origin-form targets") }
        return (parts[0], parts[1])
    }

    private static let tokenChars = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    private static func headerLine(_ line: String) throws -> (String, String) {
        guard let first = line.first, first != " ", first != "\t" else { throw HTTPReject("obs-fold or empty header") }
        guard let colon = line.firstIndex(of: ":") else { throw HTTPReject("header without colon") }
        let name = String(line[..<colon])
        guard !name.isEmpty, name.allSatisfy(tokenChars.contains) else { throw HTTPReject("bad header name") }
        let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return (name, value)
    }

    private static func isHostName(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 253
            && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        host.range(of: #"^(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func bodyFraming(_ headers: [(name: String, value: String)]) throws -> HTTPRequestHead.Body {
        let te = headers.first { $0.name.lowercased() == "transfer-encoding" }?.value
        let cl = headers.first { $0.name.lowercased() == "content-length" }?.value
        switch (te, cl) {
        case (.some, .some): throw HTTPReject("both Content-Length and Transfer-Encoding")
        case let (.some(te), nil):
            guard te.lowercased() == "chunked" else { throw HTTPReject("Transfer-Encoding must be chunked") }
            return .chunked
        case let (nil, .some(cl)):
            guard (1...10).contains(cl.count), cl.allSatisfy(\.isASCIIDigit), let n = Int(cl) else {
                throw HTTPReject("bad Content-Length")
            }
            return n == 0 ? .none : .length(n)
        case (nil, nil): return .none
        }
    }

    // MARK: Path

    /// Characters that must never arrive percent-encoded: path structure, and unreserved
    /// characters whose encoded form would only exist to dodge a rule.
    private static func forbiddenEncoded(_ byte: UInt8) -> Bool {
        let c = Character(UnicodeScalar(byte))
        return c == "/" || c == "." || c == "\\" || c == "-" || c == "_" || c == "~"
            || (c.isASCII && (c.isLetter || c.isNumber))
    }

    /// The only places a `/` may arrive encoded: the last segment of a branch ref, a label, or a
    /// ref lookup (`git/ref/tags%2F0.7.0`, `git/matching-refs/…`: GitHub only reads there; how
    /// `gh attestation verify` finds a release tag), because those names contain `/` and gh sends
    /// them as one escaped segment. Owner and repo stay literal, so an encoded slash can't move a
    /// request to another route.
    private static let encodedSlashRoutes =
        #"^/repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/(git/refs/heads|git/ref|git/matching-refs|labels|issues/[0-9]+/labels)/[^/]+$"#

    /// A name segment whose encoded slashes are allowed: decoded, none of its parts may be empty,
    /// `.` or `..`, so it can't be read as a dot segment by anyone who decodes before routing.
    private static func encodedSlashAllowed(_ path: String) -> Bool {
        guard path.range(of: encodedSlashRoutes, options: .regularExpression) != nil,
              let last = path.split(separator: "/").last,
              let decoded = String(last).removingPercentEncoding
        else { return false }
        return decoded.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !["", ".", ".."].contains($0) }
    }

    static func checkPath(_ path: String) throws {
        guard path.hasPrefix("/") else { throw HTTPReject("path must start with /") }
        let slashOK = path.range(of: "%2f", options: .caseInsensitive) != nil && encodedSlashAllowed(path)
        // `;` too: servers that strip matrix parameters (Jersey, Tomcat) would route `users;x` as
        // `users` and `..;` as `..` after the policy saw something else. gh sends `;` as %3B.
        for bad in ["//", "/./", "/../", "\\", "#", ";"] where path.contains(bad) {
            throw HTTPReject("path contains \(bad)")
        }
        if path.hasSuffix("/.") || path.hasSuffix("/..") { throw HTTPReject("path ends with a dot segment") }
        let bytes = Array(path.utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%") {
                guard i + 2 < bytes.count, let value = UInt8(String(decoding: bytes[i + 1...i + 2], as: UTF8.self), radix: 16) else {
                    throw HTTPReject("bad percent-encoding")
                }
                if forbiddenEncoded(value), !(value == UInt8(ascii: "/") && slashOK) {
                    throw HTTPReject("path encodes a character that must be literal")
                }
                i += 3
            } else {
                i += 1
            }
        }
    }

    // MARK: Rewrite

    /// The head sent upstream: client credentials and hop-by-hop headers dropped, the real
    /// credential added for inject hosts, framing recomputed, one request per connection.
    /// `host` and `target` replace the client's for profiles with a fixed upstream (and Discord's
    /// path secret).
    static func upstreamHead(_ head: HTTPRequestHead, host: String? = nil, target: String? = nil,
                             authorization: String?, bodyLength: Int, alsoDrop: Set<String> = []) -> Data {
        var out = "\(head.method) \(target ?? head.target) HTTP/1.1\r\nHost: \(host ?? head.host)\r\n"
        for (name, value) in head.headers {
            let lower = name.lowercased()
            if droppedHeaders.contains(lower) || alsoDrop.contains(lower) || lower.hasPrefix("proxy-") { continue }
            out += "\(name): \(value)\r\n"
        }
        if let authorization { out += "Authorization: \(authorization)\r\n" }
        if bodyLength > 0 || ["POST", "PUT", "PATCH"].contains(head.method) { out += "Content-Length: \(bodyLength)\r\n" }
        out += "Connection: close\r\n\r\n"
        return Data(out.utf8)
    }

    /// The response head with Set-Cookie removed. `head` ends with CRLF CRLF.
    static func clientResponseHead(_ head: [UInt8]) -> Data {
        let text = String(decoding: head, as: UTF8.self)
        let kept = text.components(separatedBy: "\r\n").filter { !$0.lowercased().hasPrefix("set-cookie:") }
        return Data(kept.joined(separator: "\r\n").utf8)
    }

    /// A small response Keyling writes itself (denials, upstream failures).
    static func response(status: Int, message: String) -> Data {
        let reason = [400: "Bad Request", 403: "Forbidden", 421: "Misdirected Request", 502: "Bad Gateway"][status] ?? "Error"
        let json = (try? JSONSerialization.data(withJSONObject: ["message": message])) ?? Data("{}".utf8)
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\n".utf8)
        out += Data("Content-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8)
        return out + json
    }
}

/// Reads bytes from somewhere (a socket, or a buffer in tests).
protocol ByteSource {
    /// Up to `max` bytes; empty at end of stream. Throws on timeout or error.
    mutating func read(max: Int) throws -> [UInt8]
}

/// Buffered reading on top of a ByteSource: the head, exact lengths, and strict chunked bodies.
struct HTTPReader<Source: ByteSource> {
    var source: Source
    private var buffer: [UInt8] = []

    init(_ source: Source) { self.source = source }

    private mutating func fill() throws -> Bool {
        let more = try source.read(max: 64 * 1024)
        buffer += more
        return !more.isEmpty
    }

    /// Bytes up to and including the first CRLF CRLF, at most `limit` bytes.
    mutating func readHead(limit: Int = HTTPHead.maxHeadBytes) throws -> [UInt8] {
        var scanned = 0
        while true {
            if buffer.count >= 4 {
                for i in max(scanned, 3)..<buffer.count where buffer[i - 3...i].elementsEqual([13, 10, 13, 10]) {
                    guard i + 1 <= limit else { throw HTTPReject("head too large") }
                    let head = Array(buffer[...i])
                    buffer.removeFirst(i + 1)
                    return head
                }
                scanned = buffer.count
            }
            guard buffer.count <= limit else { throw HTTPReject("head too large") }
            guard try fill() else { throw HTTPReject("connection closed before the head ended") }
        }
    }

    mutating func readExactly(_ n: Int) throws -> [UInt8] {
        while buffer.count < n {
            guard try fill() else { throw HTTPReject("body shorter than declared") }
        }
        let out = Array(buffer.prefix(n))
        buffer.removeFirst(n)
        return out
    }

    private mutating func readLine(max: Int) throws -> String {
        while true {
            if let lf = buffer.firstIndex(of: 10) {
                guard lf > 0, buffer[lf - 1] == 13 else { throw HTTPReject("bare LF in chunked body") }
                let line = String(decoding: buffer[..<(lf - 1)], as: UTF8.self)
                buffer.removeFirst(lf + 1)
                return line
            }
            guard buffer.count <= max else { throw HTTPReject("chunk line too long") }
            guard try fill() else { throw HTTPReject("connection closed inside a chunked body") }
        }
    }

    /// Hex sizes only: no extensions, no trailers, at most `cap` bytes in total.
    mutating func readChunked(cap: Int) throws -> [UInt8] {
        var body: [UInt8] = []
        while true {
            let line = try readLine(max: 16)
            guard (1...8).contains(line.count), line.allSatisfy(\.isASCIIHexDigit), let size = Int(line, radix: 16) else {
                throw HTTPReject("bad chunk size")
            }
            if size == 0 {
                guard try readLine(max: 2).isEmpty else { throw HTTPReject("chunked trailers not allowed") }
                return body
            }
            guard body.count + size <= cap else { throw HTTPReject("body too large") }
            body += try readExactly(size)
            guard try readLine(max: 2).isEmpty else { throw HTTPReject("chunk not followed by CRLF") }
        }
    }

    /// The request body by the head's framing, capped.
    mutating func readBody(_ framing: HTTPRequestHead.Body, cap: Int) throws -> [UInt8] {
        switch framing {
        case .none: return []
        case .length(let n):
            guard n <= cap else { throw HTTPReject("body too large") }
            return try readExactly(n)
        case .chunked: return try readChunked(cap: cap)
        }
    }
}

/// In-memory source for tests and for already-read bytes.
struct BufferSource: ByteSource {
    var bytes: [UInt8]
    var step: Int = 7

    mutating func read(max: Int) throws -> [UInt8] {
        let n = min(max, step, bytes.count)
        defer { bytes.removeFirst(n) }
        return Array(bytes.prefix(n))
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIIHexDigit: Bool { isASCIIDigit || ("a"..."f").contains(self) || ("A"..."F").contains(self) }
}
