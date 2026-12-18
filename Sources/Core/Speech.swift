import Foundation

/// One keystroke-level step typed into an agent's terminal.
public enum KeyStep: Equatable, Sendable {
    case text(String)   // literal characters, no newline
    case returnKey
    case escape
    case pause          // let the TUI redraw before the next step
}

/// What a cat says in its speech bubble, and how each reply reaches the agent.
/// Pure: built from a Session snapshot so it can be tested without any UI.
public struct Speech: Equatable, Sendable {
    public enum Mood: Equatable, Sendable { case permission, question, done, error, status }

    public enum Reply: Equatable, Sendable {
        case hook(allow: Bool)   // answer the waiting PermissionRequest hook (no typing)
        case handoff             // release the waiting hook so the terminal shows its own prompt
        case keys([KeyStep])     // type into the session's terminal
        case openTerminal
        case open(String)        // open a file or link on this Mac (nothing is typed anywhere)
    }

    public struct Choice: Equatable, Sendable {
        public var label: String
        public var reply: Reply
        public var primary = false
    }

    /// How free text typed in the bubble is delivered.
    public enum TextReply: Equatable, Sendable {
        case hookDeny                     // deny the waiting hook and pass the text to the agent
        case keys(prefix: [KeyStep])      // prefix, then the text, then Return
        case queue                        // the agent is busy: hold the text until its turn ends
    }

    public var mood: Mood
    public var headline: String
    public var text: String
    public var choices: [Choice]
    public var textReply: TextReply?
    public var placeholder: String
    /// Identifies the moment being answered; a reply is only delivered while it still matches.
    public var token: String
    /// Small print under the sentence: the exact command or file, so you can check before allowing.
    public var detail: String? = nil
    /// Context above the sentence, the findings under it, and what the reply asks of you.
    public var lead: String? = nil
    public var points: [String] = []
    public var need: String? = nil
    /// Files this reply points to that the cat may open on its own (full paths).
    public var autoOpen: [String] = []

    public var needsAnswer: Bool { mood == .permission || mood == .question }

    public static func token(_ s: Session) -> String {
        "\(s.id)|\(s.state.rawValue)|\(s.stateSince.timeIntervalSince1970)"
    }

    /// - canType: the session's terminal can be typed into (Terminal.app / iTerm2, or unknown).
    /// - appName: where the session lives, for "Open in …" when it can't be typed into.
    public static func make(_ s: Session, hookPending: Bool, canType: Bool = true, appName: String? = nil) -> Speech {
        var sp = base(s, hookPending: hookPending)
        guard !canType else { return sp }
        // No way to type there: drop keystroke replies and offer the jump instead.
        sp.choices = sp.choices.filter { if case .keys = $0.reply { return false }; return true }
        if case .keys? = sp.textReply { sp.textReply = nil }
        if sp.textReply == .queue { sp.textReply = nil }
        let onlyOpeners = !sp.choices.contains { if case .open = $0.reply { return false }; return true }
        if onlyOpeners, sp.needsAnswer || sp.mood == .done {
            sp.choices = [.init(label: "Answer in \(appName ?? "the terminal")", reply: .openTerminal, primary: true)]
        }
        return sp
    }

    /// Commands where a one-tap Allow is a bad default.
    static func looksDestructive(_ text: String) -> Bool {
        let t = text.lowercased()
        // "--force" also matches "--force-with-lease"; that's acceptable, it's still a force push.
        return ["rm -r", "rm -f", "--force", "push -f", "reset --hard", "clean -f", "drop table", "drop database",
                "sudo ", "mkfs", "dd if=", "chmod -r", "chown -r", "truncate "].contains { t.contains($0) }
    }

    private static func base(_ s: Session, hookPending: Bool) -> Speech {
        let token = token(s)
        let claude = s.agent == .claude
        switch s.state {
        case .permission:
            let what = s.activity ?? "use a tool"
            let risky = looksDestructive(what)
            // Say what it wants in a sentence; the raw command goes in small print underneath.
            let ask = s.ask ?? s.activity.map(Summary.askFromLabel) ?? "I need your OK to continue."
            let detail = s.activity.flatMap { $0 == ask ? nil : $0 }
            let headline = risky ? "Careful! Is this OK?" : "Can I do this?"
            if hookPending {
                return Speech(mood: .permission, headline: headline, text: ask,
                              choices: [.init(label: "Allow", reply: .hook(allow: true), primary: !risky),
                                        .init(label: "Deny", reply: .hook(allow: false), primary: risky),
                                        .init(label: "In terminal", reply: .handoff)],
                              textReply: .hookDeny, placeholder: "Or say what to do instead…", token: token, detail: detail)
            }
            // Claude Code: "1" = Yes, Esc = No. Codex: "y" / "n".
            let yes: [KeyStep] = claude ? [.text("1")] : [.text("y")]
            let no: [KeyStep] = claude ? [.escape] : [.text("n")]
            return Speech(mood: .permission, headline: headline, text: ask,
                          choices: [.init(label: "Allow", reply: .keys(yes), primary: !risky),
                                    .init(label: "Deny", reply: .keys(no), primary: risky)],
                          textReply: claude ? .keys(prefix: [.escape, .pause]) : nil,
                          placeholder: "Or say what to do instead…", token: token, detail: detail)

        case .question:
            // Digits pick options 1–9 only, and an empty or longer list has no safe digit mapping.
            if let q = s.question, claude, q.multiSelect || q.more > 0 || q.options.isEmpty || q.options.count > 9 {
                // Multi-part and multi-select questions need the terminal's own picker.
                let note = q.multiSelect ? "(pick several in the terminal)" : "(+\(q.more) more questions in the terminal)"
                // You can still leave a message: it goes out once the question is settled.
                return Speech(mood: .question, headline: "Pick for me?", text: q.text + "\n" + note,
                              choices: [.init(label: "Answer in terminal", reply: .openTerminal, primary: true)],
                              textReply: .queue, placeholder: "Queue a message for after…", token: token)
            }
            if let q = s.question, claude {
                let text = q.text
                let choices = q.options.enumerated().map { i, label in
                    Choice(label: label, reply: .keys([.text("\(i + 1)")]), primary: i == 0)
                }
                // The entry after the listed options is Claude's "type something" field.
                return Speech(mood: .question, headline: "Pick one for me?", text: text, choices: choices,
                              textReply: .keys(prefix: [.text("\(q.options.count + 1)"), .pause]),
                              placeholder: "Type your own answer…", token: token)
            }
            let text = s.lastMessage.map { Summary.ask($0) } ?? "I'm waiting for you."
            var sp = Speech(mood: .question, headline: "Your turn", text: text,
                            choices: yesNo(text), textReply: .keys(prefix: []),
                            placeholder: "Reply…", token: token)
            enrich(&sp, from: s)
            return sp

        case .done:
            // Ending on a question means it's waiting on you: keep the bubble up until answered.
            let asks = s.asksForReply
            // One sentence: the question it ends on, or the gist of what it finished.
            let text = s.lastMessage.map { asks ? Summary.ask($0) : Summary.firstSentence($0) }
                ?? s.activity.map { "Finished \($0)" } ?? "All done!"
            var sp = Speech(mood: asks ? .question : .done, headline: asks ? "Question for you" : "All done!", text: text,
                            choices: yesNo(text), textReply: .keys(prefix: []),
                            placeholder: "Reply to keep going…", token: token)
            enrich(&sp, from: s)
            return sp

        case .error:
            // The agent is back at its prompt after an error: tell it what to do next.
            return Speech(mood: .error, headline: "I hit a snag", text: s.activity ?? "Something went wrong.",
                          choices: [.init(label: "Open terminal", reply: .openTerminal, primary: true)],
                          textReply: .keys(prefix: []), placeholder: "Tell me what to do…", token: token)

        case .working, .thinking:
            // A brief of the request it's on and what it's doing now; anything you type is queued
            // for when this turn ends, so it can't land on a prompt mid-turn.
            let w = Summary.working(s)
            return Speech(mood: .status, headline: s.state == .working ? "Working on it" : "Thinking it over",
                          text: w.text, choices: [], textReply: .queue,
                          placeholder: "Queue a message for later…", token: token, detail: w.detail, points: w.points)

        case .idle:
            return Speech(mood: .status, headline: "Napping", text: s.lastMessage.map { Summary.firstSentence($0) } ?? "Nothing to do right now.",
                          choices: [], textReply: .keys(prefix: []), placeholder: "Give me a task…", token: token)

        case .gone:
            return Speech(mood: .status, headline: "Gone home", text: "This session has ended.",
                          choices: [], textReply: nil, placeholder: "", token: token)
        }
    }

    /// Adds what the whole reply says: context, findings, what it asks of you, and the files it points to.
    private static func enrich(_ sp: inout Speech, from s: Session) {
        guard let msg = s.lastMessage, !msg.isEmpty else { return }
        let d = Summary.digest(msg)
        sp.points = d.points
        if sp.mood == .question {
            if !d.lead.isEmpty, d.lead != sp.text { sp.lead = d.lead }
        } else if let need = d.need, need != sp.text { sp.need = need }
        let targets = OpenTargets.find(in: msg, cwd: s.cwd, exists: fileExists)
        sp.autoOpen = targets.filter(\.auto).map(\.path)
        let buttons = targets.prefix(3).map { t in
            Choice(label: "Open " + (t.name.count > 22 ? String(t.name.prefix(21)) + "…" : t.name), reply: .open(t.path))
        }
        sp.choices += buttons
    }
    /// Swapped in tests so Speech stays pure.
    nonisolated(unsafe) static var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    /// "I want to run the tests." → "I\u{2019}m going to run the tests." (kept for callers that want the future tense)
    static func ongoing(_ ask: String) -> String {
        for p in ["I want to ", "I want "] where ask.hasPrefix(p) {
            let rest = ask.dropFirst(p.count)
            return "I\u{2019}m going to " + rest
        }
        return ask
    }

    /// "I want to run the tests." → "I\u{2019}m running the tests." — the same sentence, underway.
    static func underway(_ ask: String) -> String {
        let p = Summary.progressive(ask)
        if p.isEmpty { return ask }
        return p.hasPrefix("working on: ") ? ongoing(ask) : "I\u{2019}m " + p + "."
    }

    /// Offer one-tap Yes/No when the agent ended on a question.
    private static func yesNo(_ text: String) -> [Choice] {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return [] }
        return [.init(label: "Yes", reply: .keys([.text("Yes"), .pause, .returnKey]), primary: true),
                .init(label: "No", reply: .keys([.text("No"), .pause, .returnKey]))]
    }

    /// Text safe to type into a terminal: one line, no control characters, capped.
    public static func typeable(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        let kept = flat.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces).prefix(2000))
    }

    /// A reply with files attached: the text, then each path escaped the way Terminal writes a
    /// dropped file. Claude Code and Codex open such paths as files or images.
    public static func withFiles(_ text: String, paths: [String]) -> String {
        let special = Set(" '\"\\()&;|<>$`!*?[]{}#~")
        let escaped = paths.map { $0.reduce(into: "") { out, ch in
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        } }
        return ([text] + escaped).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Steps for a free-text reply, or nil when this moment takes no typed text.
    public func steps(forText raw: String) -> [KeyStep]? {
        guard case .keys(let prefix)? = textReply else { return nil }
        let t = Speech.typeable(raw)
        guard !t.isEmpty else { return nil }
        return prefix + [.text(t), .pause, .returnKey]
    }
}
