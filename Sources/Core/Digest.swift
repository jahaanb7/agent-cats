import Foundation

/// A whole reply boiled down for a speech bubble: the point, the main findings, and what is asked of you.
public struct Digest: Equatable, Sendable {
    public var lead: String
    public var points: [String]
    public var need: String?
}

extension Summary {
    static let needCue = try! NSRegularExpression(
        pattern: #"\b(need you to|i need|please|let me know|tell me|pick|choose|which|your call|want you to|would you like|should i|do you want|confirm|approve|decide|waiting (on|for) you|your (answer|pick|choice))\b"#,
        options: .caseInsensitive)
    static let resultCue = try! NSRegularExpression(
        pattern: #"(\d|\b(pass|passes|passed|fail|fails|failed|built|created|fixed|found|error|works|working|added|removed|changed|installed|tested|blocked|refused|missing)\b)"#,
        options: .caseInsensitive)

    /// Reads the entire reply, not just its first line: the lead sentence, up to three points spread
    /// across the list or the body, and the last thing it asks of you.
    public static func digest(_ text: String) -> Digest {
        let all = sentences(text).filter { $0.split(separator: " ").count >= 3 }
        let lead = firstSentence(text, max: 200)

        func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        var need = all.last(where: { $0.hasSuffix("?") }) ?? all.last(where: { matches(needCue, $0) })
        if need == lead { need = nil }

        // List items and bold-led lines are the findings a person skimming would pick up.
        var bullets: [String] = []
        var inCode = false
        for raw in text.components(separatedBy: .newlines) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") { inCode.toggle(); continue }
            guard !inCode else { continue }
            let isItem = l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("+ ") || l.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) != nil
            guard isItem, let first = sentences(l).first, first.split(separator: " ").count >= 3 else { continue }
            bullets.append(clip(first, 110))
        }
        var pool = bullets
        if pool.isEmpty {
            pool = all.dropFirst().filter { matches(resultCue, $0) }.map { clip($0, 120) }
        }
        pool = pool.filter { $0 != lead && $0 != need && !lead.hasPrefix($0) }
        var seen = Set<String>(); pool = pool.filter { seen.insert($0).inserted }
        // More than three: take the first, the middle and the last, so the whole reply is represented.
        let points: [String]
        if pool.count > 3 { points = [pool[0], pool[pool.count / 2], pool[pool.count - 1]] } else { points = pool }
        return Digest(lead: lead, points: points, need: need.map { clip($0, 200) })
    }
}

/// A file or link a reply points to.
public struct OpenTarget: Equatable, Sendable {
    public var path: String          // absolute file path, or the URL string
    public var isURL: Bool
    /// Safe and expected enough that the cat may open it without being asked.
    public var auto: Bool
    public var name: String { isURL ? (URL(string: path)?.host ?? path) : (path as NSString).lastPathComponent }
}

/// Finds the files and links in an agent's message, so a cat can open what it is asking you to look at.
public enum OpenTargets {
    static let autoExt: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "pdf", "mp4", "mov", "m4v", "mp3", "wav", "txt", "md", "csv", "json", "log"]
    static let neverExt: Set<String> = ["app", "command", "sh", "zsh", "bash", "pkg", "dmg", "scpt", "workflow", "jar", "exe", "bat", "terminal", "tool", "pl", "rb", "dylib"]
    static let cue = try! NSRegularExpression(
        pattern: #"\b(open|opened|opening|view|look at|looking at|take a look|check out|review|preview|watch|see (the|this|it|these|them)|here('s| is| are)|mockups?|screenshots?|compare|pick (one|a|an|the)|choose|attached)\b"#,
        options: .caseInsensitive)

    public static func find(in text: String, cwd: String, home: String = NSHomeDirectory(), limit: Int = 4,
                            exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [OpenTarget] {
        var found: [(at: Int, raw: String)] = []
        func scan(_ pattern: String, group: Int = 1, trim: Bool = false) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                var raw = ns.substring(with: m.range(at: group))
                if trim { while let l = raw.last, ".,;:!?".contains(l) { raw.removeLast() } }
                found.append((m.range(at: group).location, raw))
            }
        }
        scan("`([^`\\n]{2,300})`")
        scan(#"(?<![\w:/.~`])(~?/[^\s`'"<>()\[\]]+)"#, trim: true)
        scan(#"(?<![\w/.~:`-])((?:\./)?[\w.-]+(?:/[\w.-]+)+\.[A-Za-z0-9]{1,5})\b"#, trim: true)
        scan(#"(https?://[^\s`'"<>()\[\]]+)"#, trim: true)
        scan(#"\]\(([^)\s]+)\)"#)
        found.sort { $0.at < $1.at }

        let lines = text.components(separatedBy: .newlines)
        func hasCue(_ raw: String) -> Bool {
            guard let i = lines.firstIndex(where: { $0.contains(raw) }) else { return false }
            let window = (i > 0 ? lines[i - 1] + " " : "") + lines[i]
            return cue.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)) != nil
        }

        var out: [OpenTarget] = []
        var seen = Set<String>()
        for (_, raw) in found {
            if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
                if seen.insert(raw).inserted { out.append(OpenTarget(path: raw, isURL: true, auto: false)) }
                continue
            }
            var p = raw.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("file://") { p.removeFirst(7) }
            if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
            else if !p.hasPrefix("/") { p = cwd.isEmpty ? "" : (cwd as NSString).appendingPathComponent(p) }
            guard !p.isEmpty else { continue }
            p = (p as NSString).standardizingPath
            let ext = (p as NSString).pathExtension.lowercased()
            guard !neverExt.contains(ext), exists(p), seen.insert(p).inserted else { continue }
            let parts = p.split(separator: "/").map(String.init)
            let rooted = p.hasPrefix(home + "/") || p.hasPrefix("/private/tmp/") || p.hasPrefix("/tmp/")
            let auto = rooted && autoExt.contains(ext) && !parts.contains(where: SharedFiles.blocked) && hasCue(raw)
            out.append(OpenTarget(path: p, isURL: false, auto: auto))
            if out.count >= limit { break }
        }
        return out
    }
}
