import Foundation

/// Asks GitHub what a GraphQL node id stands for: the pull request a merge prompt names ("a/b#12"
/// instead of an opaque id), and the repo a mutation writes to. Only GitHub's own answer is used:
/// the title is left out, since the agent writes it. Also sends the queued actions the user approved.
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
        ask(query, variables: ["id": node], authorization: authorization)
    }

    private static func ask(_ query: String, variables: [String: Any], authorization: String) -> Data? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let (status, data) = send("POST", "/graphql", body: body, authorization: authorization), status == 200
        else { return nil }
        return data
    }

    /// One request to GitHub's API with the real token: the status and body, or nil when GitHub
    /// didn't answer in time.
    static func send(_ method: String, _ path: String, body: Data?, authorization: String,
                     timeout: TimeInterval = timeout) -> (Int, Data)? {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let done = DispatchSemaphore(value: 0)
        var answer: (Int, Data)?
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            if let status = (response as? HTTPURLResponse)?.statusCode { answer = (status, data ?? Data()) }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return answer
    }

    /// What an issue or pull request node is: its repo, number, and for a pull request its head commit.
    static func numbered(node: String, authorization: String) -> GitHubIntent.Numbered? {
        let query = "query($id: ID!) { node(id: $id) { ... on PullRequest { number headRefOid repository { nameWithOwner } } "
            + "... on Issue { number repository { nameWithOwner } } } }"
        return ask(query, node: node, authorization: authorization).flatMap(numbered(fromAnswer:))
    }

    static func numbered(fromAnswer data: Data) -> GitHubIntent.Numbered? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let node = (json?["data"] as? [String: Any])?["node"] as? [String: Any],
              let number = node["number"] as? Int, let repo = repository(fromAnswer: data) else { return nil }
        return .init(repo: repo, number: number, headSha: node["headRefOid"] as? String)
    }

    /// A pull request's state (OPEN, CLOSED, MERGED) and head commit, as GitHub says now.
    static func pullRequest(repo: String, number: Int, authorization: String) -> GitHubIntent.PullRequestState? {
        let parts = repo.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        let query = "query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) "
            + "{ pullRequest(number: $number) { state headRefOid } } }"
        let answer = ask(query, variables: ["owner": parts[0], "name": parts[1], "number": number], authorization: authorization)
        return answer.flatMap(pullRequestState(fromAnswer:))
    }

    static func pullRequestState(fromAnswer data: Data) -> GitHubIntent.PullRequestState? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let pr = ((json?["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any],
              let state = pr["state"] as? String, let head = pr["headRefOid"] as? String else { return nil }
        return .init(state: state, headSha: head)
    }

    private static var base: URL {
        #if DEBUG
        // The harness's upstream, like every proxied request: never the real GitHub with its fake token.
        if let target = try? DebugSeams.upstreamTarget() { return URL(string: "http://\(target.host):\(target.port)")! }
        #endif
        return URL(string: "https://api.github.com")!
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
