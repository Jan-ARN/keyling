import Foundation

/// Asks GitHub what a GraphQL node id stands for: the pull request a merge prompt names ("a/b#12"
/// instead of an opaque id), and the repo a mutation writes to. Only GitHub's own answer is used:
/// the title is left out, since the agent writes it.
enum GitHubLookup {
    static let timeout: TimeInterval = 5

    static func pullRequest(node: String, authorization: String) -> String? {
        let query = "query($id: ID!) { node(id: $id) { ... on PullRequest { number repository { nameWithOwner } } } }"
        return ask(query, node: node, authorization: authorization).flatMap(name(fromAnswer:))
    }

    /// "owner/repo" in lower case for an issue, pull request, issue comment or repository node.
    /// Answers are kept: a node never moves to another repo (a transfer gives it a new id).
    static func repository(node: String, authorization: String) -> String? {
        if let known = cacheLock.withLock({ cache[node] }) { return known }
        let query = "query($id: ID!) { node(id: $id) { ... on Repository { nameWithOwner } "
            + "... on Issue { repository { nameWithOwner } } ... on PullRequest { repository { nameWithOwner } } "
            + "... on IssueComment { repository { nameWithOwner } } } }"
        guard let repo = ask(query, node: node, authorization: authorization).flatMap(repository(fromAnswer:)) else { return nil }
        cacheLock.withLock {
            if cache.count >= 1000 { cache.removeAll() }
            cache[node] = repo
        }
        return repo
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: String] = [:]

    private static func ask(_ query: String, node: String, authorization: String) -> Data? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["id": node]]) else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let done = DispatchSemaphore(value: 0)
        var answer: Data?
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer = data }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return answer
    }

    private static var endpoint: URL {
        #if DEBUG
        // The harness's upstream, like every proxied request: never the real GitHub with its fake token.
        if let target = try? DebugSeams.upstreamTarget() { return URL(string: "http://\(target.host):\(target.port)/graphql")! }
        #endif
        return URL(string: "https://api.github.com/graphql")!
    }

    /// "owner/repo#12" from the GraphQL answer, or nil when the node is not a pull request.
    static func name(fromAnswer data: Data) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let pr = (json?["data"] as? [String: Any])?["node"] as? [String: Any],
              let number = pr["number"] as? Int,
              let repo = (pr["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
        return "\(repo)#\(number)"
    }

    static func repository(fromAnswer data: Data) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let node = (json?["data"] as? [String: Any])?["node"] as? [String: Any],
              let name = node["nameWithOwner"] as? String ?? (node["repository"] as? [String: Any])?["nameWithOwner"] as? String,
              name.split(separator: "/", omittingEmptySubsequences: false).count == 2
        else { return nil }
        return name.lowercased()
    }
}
