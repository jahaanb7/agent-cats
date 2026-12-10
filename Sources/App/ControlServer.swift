import Foundation
import Network
import Security

/// The local connector for Muse: an HTTP endpoint on 127.0.0.1 only, behind a secret link.
/// Off until the user turns it on. Nothing is reachable from other machines.
final class ControlServer {
    static let port: UInt16 = 47831
    private let queue = DispatchQueue(label: "agentcats.control")
    private var listener: NWListener?
    private let rpc: ControlRPC
    private(set) var running = false

    var url: String { "http://127.0.0.1:\(Self.port)/mcp/\(rpc.token)" }

    init(backend: ControlBackend) { rpc = ControlRPC(backend: backend, token: Self.loadToken()) }

    private static func loadToken() -> String {
        let dir = NSHomeDirectory() + "/Library/Application Support/AgentCats"
        let path = dir + "/muse-token"
        if let t = try? String(contentsOfFile: path, encoding: .utf8), t.count >= 32 { return t.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
        return t
    }

    @discardableResult func start() -> Bool {
        guard !running else { return true }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let l = try? NWListener(using: params) else { StartupLog.write("Muse connector: could not listen"); return false }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { state in if case .failed(let e) = state { StartupLog.write("Muse connector failed: \(e)") } }
        l.start(queue: queue)
        listener = l; running = true
        StartupLog.write("Muse connector listening on 127.0.0.1:\(Self.port)")
        return true
    }

    func stop() { listener?.cancel(); listener = nil; running = false; StartupLog.write("Muse connector stopped") }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        // A stuck client must not hold a connection open.
        queue.asyncAfter(deadline: .now() + 20) { c.cancel() }
        receive(c, Data())
    }

    private func receive(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var b = buf; if let data { b.append(data) }
            switch ControlHTTP.parse(b) {
            case .bad: self.send(c, 400, nil)
            case .request(let r): self.route(c, r)
            case .incomplete: if done || err != nil { c.cancel() } else { self.receive(c, b) }
            }
        }
    }

    private func route(_ c: NWConnection, _ r: ControlHTTP.Request) {
        if let status = rpc.authorize(r) { send(c, status, nil); return }
        switch r.method {
        case "POST":
            rpc.handle(r.body) { [weak self] out in self?.send(c, out == nil ? 202 : 200, out) }
        case "GET": send(c, 405, nil)    // no server-sent event stream
        case "DELETE": send(c, 200, nil)
        default: send(c, 405, nil)
        }
    }

    private func send(_ c: NWConnection, _ status: Int, _ body: Data?) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 405: "Method Not Allowed"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nConnection: close\r\nContent-Length: \(body?.count ?? 0)\r\n"
        if body != nil { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        var out = Data(head.utf8); if let body { out.append(body) }
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
