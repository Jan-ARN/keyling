"""Plain-HTTP stand-in for api.github.com in the proxy harness. Records what it receives."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[1]
PORT_FILE = sys.argv[2]


def node_answer(body):
    """Keyling asking GitHub about a node or a pull request. Ids "N:owner/repo" are in that repo,
    "P:owner/repo#12" is pull request 12 there (head abc123), others are nowhere. Pull request 99
    is closed."""
    try:
        request = json.loads(body)
    except ValueError:
        return None
    if not isinstance(request, dict):
        return None
    query, variables = str(request.get("query")), request.get("variables") or {}
    if "pullRequest(number" in query:
        state = "CLOSED" if variables.get("number") == 99 else "OPEN"
        return {"data": {"repository": {"pullRequest": {"state": state, "headRefOid": "abc123"}}}}
    if "nameWithOwner" not in query:
        return None
    node = str(variables.get("id", ""))
    if node.startswith("P:"):
        repo, number = node[2:].split("#")
        return {"data": {"node": {"number": int(number), "headRefOid": "abc123", "repository": {"nameWithOwner": repo}}}}
    repo = {"repository": {"nameWithOwner": node[2:]}} if node.startswith("N:") else None
    return {"data": {"node": repo}}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def handle_any(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode("utf-8", "replace") if length else ""
        with open(LOG, "a") as f:
            f.write(json.dumps({"method": self.command, "path": self.path, "headers": dict(self.headers.items()), "body": body}) + "\n")
        if self.path.startswith("/slow") or self.path.startswith("/api/slow"):
            time.sleep(2)
        payload = json.dumps({"login": "tester"} if self.path == "/user" else node_answer(body) or {"data": {}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Set-Cookie", "session=leak")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_any

    def log_message(self, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
