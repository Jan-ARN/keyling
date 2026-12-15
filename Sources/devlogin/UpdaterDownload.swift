import CryptoKit
import Foundation

// MARK: - The CI build of a release

/// One file attached to a GitHub release, as the REST API lists it.
struct ReleaseAsset: Decodable, Equatable {
    var id: Int
    var name: String
    var size: Int
    var state: String?
}

/// The three files a release needs before Keyling installs the CI build instead of building it.
struct PrebuiltAssets: Equatable {
    var zip: ReleaseAsset
    var checksum: ReleaseAsset
    var signature: ReleaseAsset
}

/// Why the CI build was not used. `reason` is shown as is, above "Build on This Mac".
struct PrebuiltRefusal: Error, Equatable {
    var reason: String
}

/// The pure checks on a CI download, apart from the network.
enum Prebuilt {
    static let repo = BuildIdentity.releaseRepo
    static let apiHost = "api.github.com"
    /// Where GitHub redirects an asset download (the same hosts the gh proxy passes without the token).
    static let redirectHosts: Set<String> = ["objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    static let maxZipBytes = 300 * 1024 * 1024
    static let maxSmallBytes = 64 * 1024
    static let bundleID = BuildIdentity.bundleID

    static func zipName(_ tag: String) -> String { "Keyling-\(tag).zip" }

    static func releaseURL(tag: String) -> URL? {
        guard SemVer(tag: tag) != nil else { return nil }
        return URL(string: "https://\(apiHost)/repos/\(repo)/releases/tags/\(tag)")
    }

    static func assetURL(_ asset: ReleaseAsset) -> URL {
        URL(string: "https://\(apiHost)/repos/\(repo)/releases/assets/\(asset.id)")!
    }

    /// Only GitHub's download hosts, over https, on the default port.
    static func redirectAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(), url.port == nil, url.user == nil else { return false }
        return redirectHosts.contains(host)
    }

    static func select(_ assets: [ReleaseAsset], tag: String) -> Result<PrebuiltAssets, PrebuiltRefusal> {
        let name = zipName(tag)
        func uploaded(_ n: String) -> ReleaseAsset? { assets.first { $0.name == n && ($0.state ?? "uploaded") == "uploaded" } }
        guard let zip = uploaded(name), let checksum = uploaded(name + ".sha256") else {
            return .failure(PrebuiltRefusal(reason: "The release on GitHub has no ready-made build."))
        }
        guard let signature = uploaded(name + ".sig") else {
            return .failure(PrebuiltRefusal(reason: "The ready-made build is not signed by you yet."))
        }
        guard zip.size > 0, zip.size <= maxZipBytes else { return .failure(PrebuiltRefusal(reason: "The ready-made build has an odd size.")) }
        guard checksum.size <= maxSmallBytes, signature.size <= maxSmallBytes else {
            return .failure(PrebuiltRefusal(reason: "The release's checksum or signature file is too large."))
        }
        return .success(PrebuiltAssets(zip: zip, checksum: checksum, signature: signature))
    }

    static func parseAssets(_ data: Data, tag: String) -> Result<PrebuiltAssets, PrebuiltRefusal> {
        struct Release: Decodable {
            var tag_name: String
            var draft: Bool?
            var assets: [ReleaseAsset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data), release.tag_name == tag, release.draft != true else {
            return .failure(PrebuiltRefusal(reason: "GitHub's answer about \(tag) could not be read."))
        }
        return select(release.assets, tag: tag)
    }

    /// `shasum -a 256` output: "<hex>  Keyling-vX.Y.Z.zip".
    static func parseChecksum(_ text: String, tag: String) -> String? {
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "*" }).map(String.init)
        guard parts.count == 2, parts[1] == zipName(tag), parts[0].wholeMatch(of: #/[0-9a-f]{64}/#) != nil else { return nil }
        return parts[0]
    }

    static func sha256(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The download's own files, in the order the app checks them. nil means the CI build can be used.
    static func verify(zipSHA256: String, checksumText: String, signatureText: String, release: RemoteRelease,
                       signers: String = ReleaseSigners.allowedSigners) -> PrebuiltRefusal? {
        guard parseChecksum(checksumText, tag: release.name) == zipSHA256 else {
            return PrebuiltRefusal(reason: "The download does not match its checksum.")
        }
        guard ReleaseSigning.verifyDownload(signature: signatureText, tag: release.name, commit: release.commit, sha256: zipSHA256, signers: signers) else {
            return PrebuiltRefusal(reason: "The ready-made build is not signed by you.")
        }
        return nil
    }

    /// The unpacked app's Info.plist against the release: built by CI from exactly the signed tag.
    static func checkBundle(_ info: [String: Any]?, release: RemoteRelease) -> PrebuiltRefusal? {
        guard let info else { return PrebuiltRefusal(reason: "The download has no Keyling.app in it.") }
        guard info["CFBundleIdentifier"] as? String == bundleID else { return PrebuiltRefusal(reason: "The download is not Keyling.") }
        let stamp = BuildStamp(info: info)
        guard stamp.commit == release.commit else { return PrebuiltRefusal(reason: "The download was built from another commit than \(release.name).") }
        guard stamp.version == release.name, !stamp.dirty else { return PrebuiltRefusal(reason: "The download is not stamped as \(release.name).") }
        return nil
    }

    /// `ditto -x -k` into a new folder; only a single real Keyling.app may come out.
    static func unpack(_ zip: URL, into dir: URL) -> Result<URL, PrebuiltRefusal> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dir.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return .failure(PrebuiltRefusal(reason: "Could not unpack the download.")) }
        p.waitUntilExit()
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let app = dir.appendingPathComponent("Keyling.app")
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard p.terminationStatus == 0, entries == ["Keyling.app"], values?.isDirectory == true, values?.isSymbolicLink != true else {
            return .failure(PrebuiltRefusal(reason: "The download does not hold just Keyling.app."))
        }
        return .success(app)
    }

    /// Plain words for an HTTP status from GitHub.
    static func httpReason(_ status: Int, tag: String) -> String {
        switch status {
        case 404: "GitHub has no ready-made build of \(tag), or the gh token can't see \(repo)."
        case 401, 403: "GitHub refused the download (HTTP \(status)). The gh token may not reach \(repo)."
        case 300..<400: "GitHub sent the download somewhere Keyling does not trust."
        default: "Could not download \(tag) from GitHub (HTTP \(status))."
        }
    }
}

// MARK: - Fetching from GitHub

/// GET requests to api.github.com with the gh token, following a redirect only to GitHub's download
/// hosts and without the token. Synchronous: runs on the updater's queue. Nothing is cached or logged.
final class GitHubFetch: NSObject, URLSessionDownloadDelegate {
    enum Failure: Error, Equatable {
        case status(Int)
        case tooLarge
        case cancelled
        case network
    }

    private let token: String
    private var session: URLSession!
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var destination: URL?
    private var maxBytes = 0
    private var result: Result<Void, Failure> = .failure(.network)
    private let done = DispatchSemaphore(value: 0)
    private var onProgress: ((Double) -> Void)?

    init(token: String) {
        self.token = token
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 15 * 60
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// The session holds its delegate; this ends both, and with them the token.
    func close() { session.invalidateAndCancel() }

    /// Downloads `url` (on api.github.com) to `to`. Throws `Failure`.
    func get(_ url: URL, accept: String, to: URL, maxBytes: Int, progress: ((Double) -> Void)? = nil) throws {
        guard url.scheme == "https", url.host == Prebuilt.apiHost else { throw Failure.network }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("keyling-updater", forHTTPHeaderField: "User-Agent")
        lock.withLock {
            destination = to
            self.maxBytes = maxBytes
            onProgress = progress
            result = .failure(.network)
            task = cancelled ? nil : session.downloadTask(with: request)
            task?.resume()
        }
        if lock.withLock({ task == nil }) { throw Failure.cancelled }
        done.wait()
        if case .failure(let f) = lock.withLock({ result }) { throw lock.withLock({ cancelled }) ? Failure.cancelled : f }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard Prebuilt.redirectAllowed(request.url), let url = request.url else { return completionHandler(nil) }
        var clean = URLRequest(url: url)
        clean.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        clean.setValue("keyling-updater", forHTTPHeaderField: "User-Agent")
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let (limit, progress) = lock.withLock { (maxBytes, onProgress) }
        if totalBytesWritten > Int64(limit) || totalBytesExpectedToWrite > Int64(limit) {
            lock.withLock { result = .failure(.tooLarge) }
            downloadTask.cancel()
            return
        }
        if totalBytesExpectedToWrite > 0 { progress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        lock.withLock {
            guard status == 200 else {
                result = .failure(.status(status))
                return
            }
            let size = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            guard size <= maxBytes, let destination else {
                result = .failure(.tooLarge)
                return
            }
            try? FileManager.default.removeItem(at: destination)
            result = (try? FileManager.default.moveItem(at: location, to: destination)) != nil ? .success(()) : .failure(.network)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            if error != nil, case .success = result { result = .failure(.network) }
        }
        done.signal()
    }
}
