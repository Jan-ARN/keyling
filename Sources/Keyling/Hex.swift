import CryptoKit
import Foundation
import Security

/// Lowercase hex for digests, cdhashes and random tokens. Stored hashes and pins compare against
/// this form, so it must stay lowercase.
enum Hex {
    static func string(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> String { string(SHA256.hash(data: data)) }

    static func sha256(_ text: String) -> String { sha256(Data(text.utf8)) }

    /// Read in chunks, so a large download is never held in memory whole.
    static func sha256(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return string(hasher.finalize())
    }

    /// `byteCount` bytes from the system CSPRNG; nil if it fails, so no caller ever gets a weak token.
    static func random(byteCount: Int) -> String? {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return string(bytes)
    }
}
