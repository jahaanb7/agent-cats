import Foundation

/// What a connected assistant (Muse) may ask of Agent Cats. Every closure is supplied by the app,
/// so this file has no UI and can be tested on its own.
struct ControlBackend {
    var cats: () -> [[String: Any]]
    var requests: () -> [[String: Any]]
    /// Answers a waiting approval. `done` gets a one-line result.
    var answer: (_ id: String, _ allow: Bool, _ done: @escaping (String) -> Void) -> Void
    /// Queues a message for a cat (by name). Returns a one-line result.
    var queue: (_ cat: String, _ text: String) -> String
    var canAnswer: () -> Bool
    var shareRoot: () -> URL?
}

/// Read-only access to one shared folder. Anything outside it, any symlink out of it, and anything
/// that looks like a secret is refused.
enum SharedFiles {
    static let maxBytes = 200_000
    static let blockedDirs: Set<String> = [".git", ".ssh", ".gnupg", ".aws", ".gstack", ".claude"]
    static let blockedExt: Set<String> = ["pem", "key", "p12", "pfx", "keychain", "mobileprovision"]

    static func blocked(_ name: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix(".env") || blockedDirs.contains(n) { return true }
        if blockedExt.contains((n as NSString).pathExtension) { return true }
        return ["secret", "credential", "password", "token", "id_rsa", "id_ed25519"].contains { n.contains($0) }
    }

    /// The real file for a path relative to the root, or nil if it escapes the root or is blocked.
    static func resolve(_ rel: String, in root: URL) -> URL? {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let cleaned = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = (cleaned.isEmpty ? base : base.appendingPathComponent(cleaned)).standardizedFileURL.resolvingSymlinksInPath()
        let basePath = base.path, path = url.path
        guard path == basePath || path.hasPrefix(basePath + "/") else { return nil }
        let inside = path.dropFirst(basePath.count).split(separator: "/").map(String.init)
        if inside.contains(where: blocked) { return nil }
        return url
    }

    static func list(_ rel: String, in root: URL) -> String {
        guard let dir = resolve(rel, in: root) else { return "Not allowed: that path is outside the shared folder or looks like a secret." }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return "Not a folder." }
        let rows = names.filter { !$0.hasPrefix(".") && !blocked($0) }.sorted().prefix(300).map { n -> String in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path, isDirectory: &isDir)
            return isDir.boolValue ? n + "/" : n
        }
        return rows.isEmpty ? "(empty)" : rows.joined(separator: "\n")
    }

    static func read(_ rel: String, in root: URL) -> String {
        guard let file = resolve(rel, in: root), file != root.resolvingSymlinksInPath().standardizedFileURL else {
            return "Not allowed: that path is outside the shared folder or looks like a secret."
        }
        guard let h = try? FileHandle(forReadingFrom: file) else { return "Can't open that file." }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: maxBytes + 1) else { return "Can't read that file." }
        guard let text = String(data: data.prefix(maxBytes), encoding: .utf8) else { return "That file isn't text." }
        return data.count > maxBytes ? text + "\n[cut at \(maxBytes) bytes]" : text
    }
}

/// Minimal HTTP request parsing for the local connector.
enum ControlHTTP {
    struct Request { var method: String; var path: String; var headers: [String: String]; var body: Data }
    enum Parsed { case incomplete, bad, request(Request) }

    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 16_384 ? .bad : .incomplete }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .bad }
        let lines = head.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= 1_000_000 else { return .bad }
        let body = data[end.upperBound...]
        if body.count < length { return .incomplete }
        return .request(Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(body.prefix(length))))
    }
}

/// The Model Context Protocol over HTTP (JSON-RPC), with just the tools Agent Cats offers.
final class ControlRPC {
    let backend: ControlBackend
    let token: String
    init(backend: ControlBackend, token: String) { self.backend = backend; self.token = token }

    /// nil means the request may proceed; otherwise the HTTP status to refuse with.
    func authorize(_ r: ControlHTTP.Request) -> Int? {
        if r.headers["origin"] != nil { return 403 }   // a web page is talking, not an app
        let host = (r.headers["host"] ?? "").lowercased()
        guard host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") else { return 403 }
        let path = r.path.split(separator: "?").first.map(String.init) ?? r.path
        if path == "/mcp/\(token)" { return nil }
        if path == "/mcp", r.headers["authorization"] == "Bearer \(token)" { return nil }
        return 401
    }

    static let tools: [[String: Any]] = [
        tool("list_cats", "List the coding-agent sessions Agent Cats is watching: name, agent, project, state and queued messages.", [:], []),
        tool("pending_requests", "List permission requests waiting for an answer, with the id to answer each one.", [:], []),
        tool("answer_request", "Allow or deny one waiting permission request. Only works if the user turned on 'Let Muse answer requests'.",
             ["request_id": ["type": "string"], "decision": ["type": "string", "enum": ["allow", "deny"]]], ["request_id", "decision"]),
        tool("queue_message", "Queue a message for a cat. It is typed into that agent's terminal when its current turn ends, one message per turn.",
             ["cat": ["type": "string", "description": "The cat's name, e.g. Miso"], "text": ["type": "string"]], ["cat", "text"]),
        tool("list_files", "List files in the shared folder (read-only). Path is relative to it; empty for the top.",
             ["path": ["type": "string"]], []),
        tool("read_file", "Read a text file from the shared folder (read-only, up to 200 KB).", ["path": ["type": "string"]], ["path"]),
    ]

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }

    /// Handles one JSON-RPC body. `reply` gets the response body, or nil for a notification.
    func handle(_ body: Data, reply: @escaping (Data?) -> Void) {
        guard let obj = try? JSONSerialization.jsonObject(with: body) else {
            reply(Self.error(nil, -32700, "Parse error")); return
        }
        if let batch = obj as? [[String: Any]] {
            var out: [Any] = []; let lock = NSLock(); let group = DispatchGroup()
            for m in batch {
                group.enter()
                one(m) { r in if let r, let j = try? JSONSerialization.jsonObject(with: r) { lock.lock(); out.append(j); lock.unlock() }; group.leave() }
            }
            group.notify(queue: .global()) { reply(out.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: out)) }
        } else if let m = obj as? [String: Any] { one(m, reply: reply) }
        else { reply(Self.error(nil, -32600, "Invalid request")) }
    }

    private func one(_ m: [String: Any], reply: @escaping (Data?) -> Void) {
        let id = m["id"]
        guard let method = m["method"] as? String else { reply(Self.error(id, -32600, "Invalid request")); return }
        guard id != nil else { reply(nil); return }   // notification
        let params = m["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let v = params["protocolVersion"] as? String ?? "2025-03-26"
            reply(Self.result(id, ["protocolVersion": v, "capabilities": ["tools": [String: Any]()],
                                   "serverInfo": ["name": "agent-cats", "version": "0.5"],
                                   "instructions": "Agent Cats watches the user's Claude Code and Codex sessions as cats. Use these tools to see who needs an answer, queue a message for a cat, and read the shared folder."]))
        case "ping": reply(Self.result(id, [String: Any]()))
        case "tools/list": reply(Self.result(id, ["tools": Self.tools]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            call(name, args) { text, isError in
                reply(Self.result(id, ["content": [["type": "text", "text": text]], "isError": isError]))
            }
        default: reply(Self.error(id, -32601, "Method not found"))
        }
    }

    private func json(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    func call(_ name: String, _ a: [String: Any], done: @escaping (String, Bool) -> Void) {
        switch name {
        case "list_cats": done(json(backend.cats()), false)
        case "pending_requests": done(json(backend.requests()), false)
        case "answer_request":
            guard let rid = a["request_id"] as? String, let d = a["decision"] as? String, d == "allow" || d == "deny" else {
                done("Need request_id and decision (allow or deny).", true); return
            }
            guard backend.canAnswer() else {
                done("Not allowed. The user must turn on 'Let Muse answer requests' in the Agent Cats menu first. Ask them to answer it themselves.", true); return
            }
            backend.answer(rid, d == "allow") { msg in done(msg, false) }
        case "queue_message":
            guard let cat = a["cat"] as? String, let text = a["text"] as? String, !text.isEmpty, text.count <= 2000 else {
                done("Need cat and text (up to 2000 characters).", true); return
            }
            done(backend.queue(cat, text), false)
        case "list_files", "read_file":
            guard let root = backend.shareRoot() else { done("No shared folder is set. Ask the user to choose one in the Agent Cats menu.", true); return }
            let p = a["path"] as? String ?? ""
            done(name == "list_files" ? SharedFiles.list(p, in: root) : SharedFiles.read(p, in: root), false)
        default: done("Unknown tool.", true)
        }
    }

    static func result(_ id: Any?, _ r: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": r])
    }
    static func error(_ id: Any?, _ code: Int, _ msg: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": msg]])
    }
}
