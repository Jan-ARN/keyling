import Foundation
import Network

/// One upstream HTTPS request over Network.framework with the system's TLS trust: send the
/// rewritten request, then stream the response back until the server closes. No redirects are
/// followed and nothing is cached; the bytes go back to gh as they come.
final class Upstream {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "devlogin.upstream")

    init(host: String) {
        #if DEBUG
        if let override = DebugSeams.upstream, let h = override.host, let port = override.port {
            connection = NWConnection(host: NWEndpoint.Host(h), port: NWEndpoint.Port(integerLiteral: UInt16(port)), using: .tcp)
            return
        }
        #endif
        connection = NWConnection(host: NWEndpoint.Host(host), port: 443, using: .tls)
    }

    deinit { connection.cancel() }

    func connect(timeout: TimeInterval = 15) throws {
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error), .waiting(let error):
                failure = error
                ready.signal()
            case .cancelled:
                failure = failure ?? CLIError("cancelled")
                ready.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        guard ready.wait(timeout: .now() + timeout) == .success else { throw CLIError("upstream connect timed out") }
        connection.stateUpdateHandler = nil
        if let failure { throw failure }
    }

    func send(_ data: Data) throws {
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        connection.send(content: data, completion: .contentProcessed { error in
            failure = error
            done.signal()
        })
        guard done.wait(timeout: .now() + 60) == .success else { throw CLIError("upstream send timed out") }
        if let failure { throw failure }
    }

    /// The next bytes, or nil once the server has closed.
    func receive(timeout: TimeInterval = 120) throws -> Data? {
        let done = DispatchSemaphore(value: 0)
        var result: Data?
        var failure: Error?
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
            result = data
            failure = error
            if complete, result?.isEmpty ?? true { result = nil }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { throw CLIError("upstream timed out") }
        if let failure {
            if case .posix(let code) = failure as? NWError, code == .ENOTCONN || code == .ECONNRESET { return nil }
            throw failure
        }
        return result
    }
}
