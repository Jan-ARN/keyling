import Foundation
import Security

/// The process on the other end of a Unix socket, as the kernel reports it. pid and pidversion
/// come from the audit token, never from anything the peer says about itself.
struct PeerIdentity {
    let pid: pid_t
    /// Changes when the pid is reused or the process execs another program.
    let pidversion: UInt32
    let code: SecCode

    private static let csValid: UInt32 = 0x1
    private static let csDebugged: UInt32 = 0x1000_0000

    static func of(socket fd: Int32) -> PeerIdentity? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let localPeerToken: Int32 = 0x006 // LOCAL_PEERTOKEN from <sys/un.h>
        guard getsockopt(fd, 0 /* SOL_LOCAL */, localPeerToken, &token, &length) == 0 else { return nil }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var guest: SecCode?
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return nil }
        // audit_token_t.val: [5] is the pid, [7] the pidversion (audit_token_to_pid / _to_pidversion).
        return PeerIdentity(pid: pid_t(bitPattern: token.val.5), pidversion: token.val.7, code: guest)
    }

    func satisfies(_ requirement: String) -> Bool { CodeSigning.satisfies(code, requirement) }

    /// Signed and valid, and nothing has attached a debugger or patched it since it started.
    var isIntact: Bool {
        var info: CFDictionary?
        // A SecCode is a SecStaticCode for this call (dynamic information needs the running code).
        guard SecCodeCopySigningInformation(unsafeBitCast(code, to: SecStaticCode.self), SecCSFlags(rawValue: kSecCSDynamicInformation), &info) == errSecSuccess,
              let status = (info as? [String: Any])?[kSecCodeInfoStatus as String] as? NSNumber
        else { return false }
        return status.uint32Value & Self.csValid != 0 && status.uint32Value & Self.csDebugged == 0
    }
}

/// Checks of the code the kernel is running, not the file on disk, so a file swapped after exec
/// can't pass. Every failure (no such pid, bad requirement, invalid signature) is false.
enum CodeSigning {
    static func guest(pid: pid_t) -> SecCode? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess else { return nil }
        return code
    }

    static func satisfies(_ code: SecCode, _ requirement: String) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    static func satisfies(pid: pid_t, _ requirement: String) -> Bool {
        guard let code = guest(pid: pid) else { return false }
        return satisfies(code, requirement)
    }
}

/// Code-signature helpers shared by the agent socket check and binary pinning.
enum CodeHash {
    /// The cdhash of the code directory the running process (or a file) was signed with, as hex.
    static func of(staticCode: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return Hex.string(unique)
    }

    /// Every architecture slice of a file, joined by commas: which slice the kernel runs
    /// (arm64 or arm64e) is its choice, and either is the same trusted build.
    static func ofFile(_ path: String) -> String? {
        var hashes: [String] = []
        for arch in ["arm64", "arm64e", "x86_64"] {
            var code: SecStaticCode?
            let attributes = [kSecCodeAttributeArchitecture: arch] as CFDictionary
            guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [], attributes, &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess, let hash = of(staticCode: code)
            else { continue }
            if !hashes.contains(hash) { hashes.append(hash) }
        }
        return hashes.isEmpty ? nil : hashes.joined(separator: ",")
    }

    /// From the running code, so it is the slice that actually executes (universal binaries).
    static let ofSelf: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return of(staticCode: unsafeBitCast(code, to: SecStaticCode.self))
    }()

    /// `cdhash` may list several slices, comma-separated.
    static func requirement(cdhash: String) -> String {
        cdhash.split(separator: ",").map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
    }
}

/// Checks that the process on the other end of agent.sock is this exact build of Keyling.
/// Release: signed by the user's certificate (designated requirement) and the same cdhash, so a
/// process that gets the signing key still can't pose as the agent without this very binary.
/// DEBUG: the ad-hoc build only has its cdhash.
enum PeerCheck {
    static let ownRequirement: String? = {
        guard let cdhash = CodeHash.ofSelf else { return nil }
        #if DEBUG
        return CodeHash.requirement(cdhash: cdhash)
        #else
        var code: SecCode?
        var staticCode: SecStaticCode?
        var designated: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &designated) == errSecSuccess, let designated,
              SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text
        else { return nil }
        return "(\(text as String)) and (\(CodeHash.requirement(cdhash: cdhash)))"
        #endif
    }()

    static func isKeyling(socket fd: Int32) -> Bool {
        guard let requirement = ownRequirement, let peer = PeerIdentity.of(socket: fd) else { return false }
        return peer.isIntact && peer.satisfies(requirement)
    }
}
