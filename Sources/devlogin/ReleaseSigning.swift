import Foundation

/// The user's release key, compiled in. The repo's `release-signers` file holds the same line (a test
/// keeps them equal), but the running app trusts only this copy: a commit that swaps the file
/// changes nothing until a build that already trusts the new key installs it.
enum ReleaseSigners {
    static let principal = "jan"
    static let keys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJMBeDKYilWkoHVEy2hqfKbGgCbw5QFwYmurkWjWpTvV"]
    /// The namespace of a release tag's signature (git's own).
    static let tagNamespace = "git"
    /// The namespace of the signature over a CI download, made by scripts/release.sh.
    static let downloadNamespace = "keyling-release"

    static var allowedSigners: String {
        keys.map { "\(principal) namespaces=\"\(tagNamespace),\(downloadNamespace)\" \($0)" }.joined(separator: "\n") + "\n"
    }
}

/// What a release tag's signature says.
enum TagSignature: Equatable {
    case valid
    /// No signature at all.
    case unsigned
    /// Signed, but not by a key in ReleaseSigners, or the tag does not name the release GitHub listed.
    case wrongKey
    /// The tag object is not in the checkout yet (the fetch failed).
    case unreadable
}

enum ReleaseSigning {
    static let signatureStart = "-----BEGIN SSH SIGNATURE-----"
    static let keygen = "/usr/bin/ssh-keygen"

    /// A raw tag object (`git cat-file tag`): git signs everything before the signature block.
    static func verifyTag(_ text: String?, release: RemoteRelease, signers: String = ReleaseSigners.allowedSigners) -> TagSignature {
        guard let text, !text.isEmpty else { return .unreadable }
        guard let start = text.range(of: "\n" + signatureStart) else {
            return text.contains("-----BEGIN PGP SIGNATURE-----") ? .wrongKey : .unsigned
        }
        let payload = String(text[..<text.index(after: start.lowerBound)])
        let signature = String(text[text.index(after: start.lowerBound)...])
        let header = payload.split(separator: "\n\n", maxSplits: 1).first.map(String.init) ?? ""
        let fields = header.split(separator: "\n").map(String.init)
        guard fields.contains("object \(release.commit)"), fields.contains("type commit"), fields.contains("tag \(release.name)") else {
            return .wrongKey
        }
        return verify(Data(payload.utf8), signature: signature, namespace: ReleaseSigners.tagNamespace, signers: signers) ? .valid : .wrongKey
    }

    /// The exact text release.sh signs for a CI download: binds the file to its tag and commit.
    static func downloadMessage(tag: String, commit: String, sha256: String) -> String {
        "keyling-release \(tag) \(commit) \(sha256)\n"
    }

    static func verifyDownload(signature: String, tag: String, commit: String, sha256: String,
                               signers: String = ReleaseSigners.allowedSigners) -> Bool {
        verify(Data(downloadMessage(tag: tag, commit: commit, sha256: sha256).utf8), signature: signature,
               namespace: ReleaseSigners.downloadNamespace, signers: signers)
    }

    /// `ssh-keygen -Y verify` against an allowed-signers file written from the compiled-in key.
    static func verify(_ message: Data, signature: String, namespace: String, signers: String) -> Bool {
        guard signature.hasPrefix(signatureStart) else { return false }
        let dir = Home.temporary.appendingPathComponent("keyling-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let signersFile = dir.appendingPathComponent("allowed_signers"), sigFile = dir.appendingPathComponent("message.sig")
            let messageFile = dir.appendingPathComponent("message")
            try Data(signers.utf8).write(to: signersFile)
            try Data(signature.utf8).write(to: sigFile)
            try message.write(to: messageFile)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: keygen)
            p.arguments = ["-Y", "verify", "-f", signersFile.path, "-I", ReleaseSigners.principal, "-n", namespace, "-s", sigFile.path]
            p.environment = ["PATH": "/usr/bin:/bin"]
            p.standardInput = try FileHandle(forReadingFrom: messageFile)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationReason == .exit && p.terminationStatus == 0
        } catch {
            return false
        }
    }
}
