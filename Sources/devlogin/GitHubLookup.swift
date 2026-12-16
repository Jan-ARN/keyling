import Foundation

/// Names the pull request behind a GraphQL node id, so a merge prompt says "a/b#12" instead of an
/// opaque id. Only GitHub's own answer is shown: the title is left out, since the agent writes it.
enum GitHubLookup {
    static let timeout: TimeInterval = 5

    static func pullRequest(node: String, authorization: String) -> String? {
        let query = "query($id: ID!) { node(id: $id) { ... on PullRequest { number repository { nameWithOwner } } } }"
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["id": node]]) else { return nil }
        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!, timeoutInterval: timeout)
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
        guard done.wait(timeout: .now() + timeout) == .success, let answer else { return nil }
        return name(fromAnswer: answer)
    }

    /// "owner/repo#12" from the GraphQL answer, or nil when the node is not a pull request.
    static func name(fromAnswer data: Data) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let pr = (json?["data"] as? [String: Any])?["node"] as? [String: Any],
              let number = pr["number"] as? Int,
              let repo = (pr["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
        return "\(repo)#\(number)"
    }
}
