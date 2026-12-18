import Foundation

/// Fixture-based checks for parsers, the state machine, layout and the installer merge.
enum SelfTest {
    static var failures = 0, passes = 0
    static func check(_ ok: Bool, _ name: String) {
        if ok { passes += 1 } else { failures += 1; print("FAIL  \(name)") }
    }

    static func run() -> Bool {
        hooks(); claudeLog(); codexLog(); timing(); layout(); keys(); installer(); approvals(); visibility(); speech()
        summaries(); approvalHolding(); workHistory(); queueing(); styling(); voice(); connector(); staleCats(); richSpeech()
        print("\(passes) passed, \(failures) failed")
        return failures == 0
    }

    static func hook(_ name: String, _ extra: [String: Any] = [:], agent: String = "claude", sid: String = "S1") -> AgentEvent? {
        var o: [String: Any] = ["hook_event_name": name, "session_id": sid, "cwd": "/tmp/proj", "_agent": agent, "_pid": 4242, "_tty": "ttys009"]
        for (k, v) in extra { o[k] = v }
        return HookParser.parse(o)
    }

    static func hooks() {
        let store = SessionStore()
        func go(_ e: AgentEvent?) -> CatState { store.apply(e!); return store.sessions["S1"]!.state }
        check(go(hook("SessionStart", ["source": "startup"])) == .idle, "hook SessionStart -> idle")
        check(store.sessions["S1"]!.pid == 4242 && store.sessions["S1"]!.tty == "ttys009", "hook carries pid/tty")
        check(go(hook("UserPromptSubmit", ["prompt": "fix the tests"])) == .thinking, "prompt -> thinking")
        check(go(hook("PreToolUse", ["tool_name": "Bash", "tool_input": ["command": "npm test"]])) == .working, "PreToolUse -> working")
        check(store.sessions["S1"]!.activity == "Bash npm test", "tool label")
        check(go(hook("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])) == .permission, "PermissionRequest -> permission")
        check(store.sessions["S1"]!.state.needsAttention, "permission needs attention")
        check(go(hook("PostToolUse", ["tool_name": "Bash"])) == .thinking, "PostToolUse -> thinking")
        check(go(hook("Notification", ["notification_type": "idle_prompt", "message": "Claude is waiting for your input"])) == .question, "idle_prompt -> question")
        check(go(hook("PreToolUse", ["tool_name": "AskUserQuestion"])) == .question, "question tool waits for user")
        check(go(hook("PostToolUse", ["tool_name": "AskUserQuestion"])) == .thinking, "answered question resumes thinking")
        check(go(hook("Stop")) == .done, "Stop -> done")
        check(go(hook("SessionEnd", ["reason": "exit"])) == .gone, "SessionEnd -> gone")
        let cx = hook("PreToolUse", ["tool_name": "exec_command", "tool_input": ["cmd": "pytest -q"], "model": "gpt-6-astra"], agent: "codex", sid: "C1")!
        check(cx.agent == .codex && cx.model == "gpt-6-astra" && cx.detail == "exec_command pytest -q", "codex hook payload")
        check(HookParser.parse(["hook_event_name": "Stop"]) == nil, "hook without session id ignored")
    }

    static func claudeLog() {
        let p = ClaudeTranscriptParser()
        let store = SessionStore()
        let lines = [
            #"{"type":"user","sessionId":"A","cwd":"/x/Orion","timestamp":"2026-11-12T10:00:00.000Z","message":{"role":"user","content":"add a login page"}}"#,
            #"{"type":"assistant","sessionId":"A","cwd":"/x/Orion","timestamp":"2026-11-12T10:00:02.000Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"thinking"}],"usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}"#,
            #"{"type":"assistant","sessionId":"A","cwd":"/x/Orion","timestamp":"2026-11-12T10:00:03.000Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/x/Orion/src/login.ts"}}],"usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}"#,
            #"{"type":"user","sessionId":"A","timestamp":"2026-11-12T10:00:04.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#,
            #"{"type":"assistant","sessionId":"A","isSidechain":true,"timestamp":"2026-11-12T10:00:05.000Z","message":{"id":"m2","model":"claude-haiku-5-5","content":[],"usage":{"input_tokens":999999,"output_tokens":1}}}"#,
            #"{"type":"ai-title","aiTitle":"Login page","sessionId":"A"}"#,
            #"{"type":"cost-state","sessionId":"A","totalCostUSD":1.25}"#,
            #"{"type":"system","subtype":"turn_duration","sessionId":"A","timestamp":"2026-11-12T10:00:09.000Z","durationMs":9000}"#
        ]
        var states: [CatState] = []
        for l in lines { for e in p.parse(line: Substring(l), fallbackSession: "A") { store.apply(e) }; if let s = store.sessions["A"] { states.append(s.state) } }
        let s = store.sessions["A"]!
        check(states.prefix(4) == [.thinking, .thinking, .working, .thinking], "claude log states \(states)")
        check(s.state == .done, "turn_duration -> done")
        check(s.usage.cacheRead == 1000 && s.usage.output == 20, "usage counted once per message id (got \(s.usage))")
        check(s.model == "claude-opus-5-5", "model from main thread, not sidechain")
        check(s.title == "Login page" && s.costUSD == 1.25, "title and agent-reported cost")
        check(s.activity == "Edit login.ts", "claude tool label uses file name")
        check(s.contextTokens == 1130, "context tokens = prompt + output of last message")
        check(s.project == "Orion", "project from cwd")
    }

    static func codexLog() {
        let p = CodexRolloutParser()
        let store = SessionStore()
        let lines = [
            #"{"timestamp":"2026-11-12T10:00:00.000Z","type":"session_meta","payload":{"id":"C9","cwd":"/x/Radio","originator":"codex-tui"}}"#,
            #"{"timestamp":"2026-11-12T10:00:01.000Z","type":"turn_context","payload":{"model":"gpt-6-astra","cwd":"/x/Radio"}}"#,
            #"{"timestamp":"2026-11-12T10:00:01.500Z","type":"event_msg","payload":{"type":"task_started","model_context_window":258400}}"#,
            #"{"timestamp":"2026-11-12T10:00:02.000Z","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{\"command\":\"pytest -q\"}"}}"#,
            #"{"timestamp":"2026-11-12T10:00:03.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":19042,"cached_input_tokens":12032,"output_tokens":51,"reasoning_output_tokens":0,"total_tokens":19093},"last_token_usage":{"total_tokens":19093},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":13.0,"window_minutes":300,"resets_at":1794367616},"secondary":{"used_percent":65.0,"window_minutes":10080,"resets_at":1794459192},"plan_type":"plus"}}}"#,
            #"{"timestamp":"2026-11-12T10:00:04.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#
        ]
        var states: [CatState] = []
        for l in lines { for e in p.parse(line: Substring(l), fallbackSession: "C9") { store.apply(e) }; states.append(store.sessions["C9"]!.state) }
        let s = store.sessions["C9"]!
        check(states == [.idle, .idle, .thinking, .working, .working, .done], "codex states \(states)")
        check(s.model == "gpt-6-astra" && s.project == "Radio", "codex model + project")
        check(s.usage.cacheRead == 12032 && s.usage.input == 7010, "codex usage split (got \(s.usage))")
        check(s.contextWindow == 258400 && s.contextTokens == 19093, "codex context")
        check(s.rateLimits.map(\.name) == ["5h", "weekly"] && s.rateLimits.last?.usedPercent == 65, "codex rate limits")
        check(s.plan == "plus", "codex plan")
        check(CodexRolloutParser.sessionId(fromPath: "/a/rollout-2026-11-10T18-03-42-01a1c7b3-f64b-75e0-92fc-886b127e988b.jsonl") == "01a1c7b3-f64b-75e0-92fc-886b127e988b", "session id from rollout file name")
    }

    static func timing() {
        let store = SessionStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var e = hook("Stop")!; e.time = t0
        store.apply(e)
        store.tick(now: t0.addingTimeInterval(10)) { _ in true }
        check(store.sessions["S1"]!.state == .done, "done holds briefly")
        store.tick(now: t0.addingTimeInterval(60)) { _ in true }
        check(store.sessions["S1"]!.state == .idle, "done -> idle after 45s")
        store.tick(now: t0.addingTimeInterval(61)) { _ in false }
        check(store.sessions["S1"]!.state == .gone, "dead process -> gone")
        store.tick(now: t0.addingTimeInterval(400)) { _ in false }
        check(store.sessions["S1"] == nil, "gone cat leaves the tree")
        // With hooks, log lines don't override state.
        let s2 = SessionStore()
        s2.apply(hook("PermissionRequest", ["tool_name": "Bash"])!)
        var logLine = AgentEvent(agent: .claude, sessionId: "S1", kind: .toolStart, source: .log); logLine.detail = "Bash x"
        s2.apply(logLine)
        check(s2.sessions["S1"]!.state == .permission, "hook state wins over log replay")
    }

    static func layout() {
        func sessions(_ n: Int, attention: Set<Int> = []) -> [Session] {
            (0..<n).map { i in
                var s = Session(id: "s\(i)", agent: .claude, at: Date(timeIntervalSince1970: Double(i)))
                s.state = attention.contains(i) ? .permission : .working
                return s
            }
        }
        let store = SessionStore()
        func ordered(_ ss: [Session]) -> [Session] {
            ss.sorted { ($0.state.needsAttention ? 0 : 1, $0.startedAt) < ($1.state.needsAttention ? 0 : 1, $1.startedAt) }
        }
        _ = store
        let e = TreeLayout.compute(ordered: [], maxWidth: 680)
        check(e.empty && e.width < 75, "no sessions: just a small post")
        let one = TreeLayout.compute(ordered: sessions(1), maxWidth: 680)
        let three = TreeLayout.compute(ordered: sessions(3), maxWidth: 680)
        let six = TreeLayout.compute(ordered: sessions(6), maxWidth: 680)
        check(one.scale == 2.5 && three.scale == 2.0 && six.scale == 2.0, "a lone cat is shown bigger (got \(one.scale), \(three.scale))")
        check(one.width < three.width && three.width < six.width, "tree grows with each session")
        check(TreeLayout.compute(ordered: sessions(1), maxWidth: 680, preferredScale: 1.0).scale == 1.0, "small setting zooms a lone cat less")
        check(six.scale == 2.0 && six.slots.count == 6 && six.width <= 680, "6 cats fit at full size")
        let many = TreeLayout.compute(ordered: sessions(30), maxWidth: 680)
        check(many.scale == 1.0 && many.width <= 680 && many.basket.isEmpty == false, "many cats: shrink to 1pt, overflow to basket (scale \(many.scale), basket \(many.basket.count))")
        check(many.slots.count + many.basket.count == 30, "no session lost")
        let mid = TreeLayout.compute(ordered: sessions(18), maxWidth: 680)
        check(mid.scale == 1.0 && mid.basket.isEmpty && mid.width <= 680, "18 cats: shrink to 1pt, all visible")
        let urgent = TreeLayout.compute(ordered: ordered(sessions(30, attention: [29, 28])), maxWidth: 300)
        check(Set(urgent.slots.map(\.sessionId)).isSuperset(of: ["s29", "s28"]), "cats that need you are never in the basket")
        check(urgent.width <= 300 || urgent.scale == 0.5, "tight budget respected")
        let tiny = TreeLayout.compute(ordered: sessions(4), maxWidth: 680, preferredScale: 1.0)
        check(tiny.scale == 1.0, "preferred size honoured")
        // Perch heights stay put when a cat joins on the left.
        let a = TreeLayout.compute(ordered: sessions(2), maxWidth: 680).slots.map(\.highPerch)
        let b = TreeLayout.compute(ordered: sessions(3), maxWidth: 680).slots.map(\.highPerch)
        check(Array(b.suffix(2)) == a, "existing perches keep their height when the tree grows")
        check(six.slots.allSatisfy { $0.x >= 0 && $0.x + TreeLayout.slotW * six.scale <= six.postX + 0.001 }, "slots sit left of the post without overlap")
        let xs = six.slots.map(\.x)
        check(zip(xs, xs.dropFirst()).allSatisfy { $1 - $0 >= TreeLayout.slotW * six.scale - 0.001 }, "slots never overlap")
    }

    static func keys() {
        check(Monitor.claudeKey(cwd: "/Users/juhi/Claude") == "-Users-juhi-Claude", "claude project slug")
        check(Monitor.claudeKey(cwd: "/Users/j/My App.v2") == "-Users-j-My-App-v2", "slug replaces spaces and dots")
        check(Monitor.claudeKey(transcript: "/h/.claude/projects/-Users-juhi-Claude/abc.jsonl") == "-Users-juhi-Claude", "slug from transcript path")
    }

    static func visibility() {
        var widget = WidgetVisibility()
        check(!widget.isExpanded, "widget starts tucked away")
        widget.update(attention: [])
        check(!widget.isExpanded, "ordinary session updates do not reveal widget")
        widget.toggle()
        check(widget.isExpanded, "pull cord opens widget")
        widget.update(attention: [])
        check(widget.isExpanded, "manual opening survives session updates")
        widget.toggle()
        check(!widget.isExpanded, "second pull tucks widget away")
        widget.update(attention: ["request-1"])
        check(widget.isExpanded, "new notification reveals widget")
        widget.hide()
        widget.update(attention: ["request-1"])
        check(!widget.isExpanded, "dismissed notification does not reopen every refresh")
        widget.update(attention: ["request-1", "request-2"])
        check(widget.isExpanded, "new request reveals room after dismissal")
        widget.update(attention: [])
        check(!widget.isExpanded, "resolved notification retracts automatic reveal")
        widget.toggle()
        widget.update(attention: ["request-3"])
        widget.update(attention: [])
        check(widget.isExpanded, "resolution keeps manually opened room visible")
        widget.hide()
        check(!widget.isExpanded, "outside click hides manually opened room")
        widget.show()
        widget.show()
        check(widget.isExpanded, "opening app reveals room even when already running")
        // Clicking in another app (your terminal) never hides a cat that is asking for you.
        var w2 = WidgetVisibility()
        w2.update(attention: ["permission-1"])
        w2.collapse()
        check(w2.isExpanded, "click elsewhere keeps a waiting request on screen")
        w2.show(); w2.collapse(); w2.update(attention: [])
        check(!w2.isExpanded, "click elsewhere tucks a room you opened yourself")
    }

    static func approvals() {
        let store = ApprovalStore()
        let object: [String: Any] = ["_agent": "claude", "hook_event_name": "PermissionRequest",
            "_waitForDecision": true, "session_id": "S", "tool_name": "Bash", "tool_input": ["command": "echo hello"]]
        let first = HookReply()
        store.add(object, reply: first)
        check(store.requests.count == 1 && first.pending, "live permission waits for decision")
        let id = store.requests[0].id
        check(store.requests[0].input.contains("echo hello"), "approval displays complete tool input")
        check(store.resolve(id, decision: .allow), "allow accepted for live request")
        check(!store.resolve(id, decision: .deny), "duplicate/stale decision rejected")
        let response = try! JSONSerialization.data(withJSONObject: first.response()!)
        check(ApprovalProtocol.validatedResponse(response) != nil, "allow uses valid Claude response schema")
        check(!first.complete(ApprovalProtocol.response(.deny)), "completed reply cannot change decision")
        let second = HookReply()
        store.add(object, reply: second)
        check(store.resolve(store.requests[0].id, decision: .deny), "deny accepted")
        let denied = second.response()!["hookSpecificOutput"] as! [String: Any]
        check((denied["decision"] as! [String: Any])["behavior"] as? String == "deny", "deny response does not grant permission")
        let expired = HookReply(timeout: -1)
        store.add(object, reply: expired)
        check(store.requests.isEmpty && expired.response()?.isEmpty == true, "expired request falls through without decision")
        let disconnected = HookReply()
        store.add(object, reply: disconnected)
        disconnected.complete([:])
        check(store.sweep() && store.requests.isEmpty, "disconnected request removed")
        let cancelled = HookReply()
        store.add(object, reply: cancelled)
        store.cancel(session: "S")
        check(cancelled.response()?.isEmpty == true && store.requests.isEmpty, "session end releases approval to agent")
        for key in ["_agent", "_waitForDecision", "hook_event_name", "tool_name"] {
            var unsupported = object
            unsupported[key] = key == "_agent" ? "codex" : key == "tool_name" ? "AskUserQuestion" : "invalid"
            let reply = HookReply()
            store.add(unsupported, reply: reply)
            check(store.requests.isEmpty && reply.response()?.isEmpty == true, "unsupported approval rejected: " + key)
        }
        var malformed = object
        malformed["tool_input"] = "not an input object"
        let invalid = HookReply()
        store.add(malformed, reply: invalid)
        check(store.requests.isEmpty && invalid.response()?.isEmpty == true, "unreviewable input cannot be approved")
        let a = HookReply(), b = HookReply()
        store.add(object, reply: a); store.add(object, reply: b)
        let ids = store.requests.map(\.id)
        check(ids.count == 2 && ids[0] != ids[1], "parallel requests have distinct identities")
        _ = store.resolve(ids[0], decision: .handoff)
        check(a.response()?.isEmpty == true && b.pending, "handoff resolves only the selected request")
        store.cancel()
        check(!b.pending, "shutdown releases all requests")
        check(ApprovalProtocol.validatedResponse(Data("{}".utf8)) == nil, "empty response makes no decision")
        check(ApprovalProtocol.validatedResponse(Data("not-json".utf8)) == nil, "malformed response makes no decision")
    }

    static func installer() {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "/x/gstack/timeline-stop-hook", "timeout": 5]]]]]
        ]
        let cmd = "\"/opt/agentcats-hook\" claude"
        let added = HookInstaller.merged(existing, events: HookInstaller.claudeEvents, command: cmd, remove: false)
        let hooks = added["hooks"] as? [String: Any] ?? [:]
        let stop = hooks["Stop"] as? [[String: Any]] ?? []
        check(stop.count == 2, "gstack Stop hook kept, ours added")
        let permission = hooks["PermissionRequest"] as! [[String: Any]]
        let permissionHook = (permission.last!["hooks"] as! [[String: Any]])[0]
        check((permissionHook["command"] as? String)?.hasSuffix("claude --approvals") == true, "Claude permission hook opts into responses")
        check(permissionHook["timeout"] as? Int == 130, "permission timeout includes fallback margin")
        check(hooks.keys.count == HookInstaller.claudeEvents.count, "all events registered")
        check(added["model"] as? String == "opus", "unrelated settings untouched")
        let again = HookInstaller.merged(added, events: HookInstaller.claudeEvents, command: cmd, remove: false)
        check(HookInstaller.render(again) == HookInstaller.render(added), "install is idempotent")
        let removed = HookInstaller.merged(added, events: HookInstaller.claudeEvents, command: nil, remove: true)
        check(HookInstaller.render(removed) == HookInstaller.render(existing), "uninstall restores the original content")

        // In-place editing keeps every other byte of the user's file.
        let original = "{\n  \"permissions\": {\"allow\": [\"Bash(x)\"]},\n  \"model\": \"opus\",\n  \"hooks\": {\n    \"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"/x/gstack\", \"timeout\": 5}]}]\n  },\n  \"zeta\": 1\n}\n"
        let doc = jsonObject(original)!
        let withOurs = HookInstaller.merged(doc, events: HookInstaller.claudeEvents, command: cmd, remove: false)
        let edited = HookInstaller.replacingHooks(in: original, with: withOurs["hooks"] as? [String: Any])
        check(edited.hasPrefix("{\n  \"permissions\": {\"allow\": [\"Bash(x)\"]},\n  \"model\": \"opus\",\n  \"hooks\": {"), "keys before hooks untouched")
        check(edited.hasSuffix("  },\n  \"zeta\": 1\n}\n"), "keys after hooks untouched")
        check(jsonObject(edited) != nil, "edited file is valid JSON")
        let back = HookInstaller.merged(jsonObject(edited)!, events: HookInstaller.claudeEvents, command: nil, remove: true)
        let restored = HookInstaller.replacingHooks(in: edited, with: back["hooks"] as? [String: Any])
        check(HookInstaller.normalized(restored) == HookInstaller.normalized(original), "round trip restores content")
        let noHooks = "{\n  \"model\": \"opus\"\n}\n"
        let added2 = HookInstaller.replacingHooks(in: noHooks, with: ["Stop": [["hooks": [["type": "command", "command": cmd]]]]])
        check(jsonObject(added2) != nil && added2.hasPrefix("{\n  \"model\": \"opus\",\n  \"hooks\": {"), "hooks appended when absent")
        let removedOnly = HookInstaller.replacingHooks(in: added2, with: nil)
        check(removedOnly == noHooks, "removing our only hooks restores the file exactly (got \(removedOnly.debugDescription))")
    }

    static func speech() {
        // AskUserQuestion: the question and its options reach the session, then clear once answered.
        let store = SessionStore()
        let first: [String: Any] = ["question": "Which database should we use?", "options": [["label": "Postgres"], ["label": "SQLite"]]]
        let ask: [String: Any] = ["questions": [first]]
        store.apply(hook("UserPromptSubmit", ["prompt": "set up storage"])!)
        store.apply(hook("PreToolUse", ["tool_name": "AskUserQuestion", "tool_input": ask])!)
        var s = store.sessions["S1"]!
        check(s.question == AgentQuestion(text: "Which database should we use?", options: ["Postgres", "SQLite"]), "AskUserQuestion parsed (got \(String(describing: s.question)))")
        var sp = Speech.make(s, hookPending: false)
        check(sp.mood == .question && sp.choices.map(\.label) == ["Postgres", "SQLite"], "question bubble offers the options")
        check(sp.choices.first?.reply == .keys([.text("1")]) && sp.choices.last?.reply == .keys([.text("2")]), "option N types N")
        check(sp.steps(forText: "MySQL\nplease") == [.text("3"), .pause, .text("MySQL please"), .pause, .returnKey], "free text picks 'type something' then types one line")
        var multi = s; multi.question?.more = 1
        check(Speech.make(multi, hookPending: false).choices.map(\.reply) == [.openTerminal], "multi-question prompts go to the terminal")
        multi = s; multi.question?.multiSelect = true
        check(Speech.make(multi, hookPending: false).textReply == .queue && Speech.make(multi, hookPending: false).choices.map(\.reply) == [.openTerminal], "multi-select answers in the terminal; typed text is queued")
        var none = s; none.question?.options = []
        check(Speech.make(none, hookPending: false).choices.map(\.reply) == [.openTerminal], "question without options goes to the terminal")
        var many = s; many.question?.options = (1...10).map { "o\($0)" }
        check(Speech.make(many, hookPending: false).choices.map(\.reply) == [.openTerminal], "more than 9 options goes to the terminal")
        check(Speech.make(s, hookPending: false, canType: false, appName: "Cursor").choices.map(\.label) == ["Answer in Cursor"], "untypeable app offers the jump only")
        let routed = hook("PermissionRequest", ["tool_name": "AskUserQuestion", "tool_input": ask])!
        check(routed.kind == .question && routed.question?.options == ["Postgres", "SQLite"], "AskUserQuestion permission check stays a question")
        store.apply(hook("Notification", ["notification_type": "idle_prompt", "message": "Claude is waiting for your input"])!)
        check(store.sessions["S1"]!.question != nil, "waiting notification keeps the open question")
        store.apply(hook("PostToolUse", ["tool_name": "AskUserQuestion"])!)
        check(store.sessions["S1"]!.question == nil, "answered question clears")

        // Permission: hook waiting -> hook buttons; otherwise keys. Deny text reaches the agent.
        store.apply(hook("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])!)
        s = store.sessions["S1"]!
        sp = Speech.make(s, hookPending: true)
        check(sp.choices.map(\.reply) == [.hook(allow: true), .hook(allow: false), .handoff] && sp.textReply == .hookDeny, "hook permission bubble: Allow, Deny, In terminal, and a chat box")
        check(Speech.make(s, hookPending: false).choices.map(\.reply) == [.keys([.text("1")]), .keys([.escape])], "terminal permission keys")
        check(sp.choices.map(\.primary) == [false, true, false], "destructive command makes Deny the default")
        check(Speech.make(s, hookPending: true, canType: false).choices.count == 3, "hook answers work even without a terminal")
        let deny = ApprovalProtocol.response(.deny, message: "use make clean\u{7}")
        let back = ApprovalProtocol.validatedResponse(try! JSONSerialization.data(withJSONObject: deny))
        let msg = ((((back.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["message"] as? String)
        check(msg == "The user declined in Agent Cats and said: use make clean", "deny message survives the hook, cleaned (got \(msg ?? "nil"))")
        check(ApprovalProtocol.response(.deny).description.contains("Denied by the user"), "plain deny unchanged")

        // Finished turn: the agent's last words, with quick Yes/No when it ended on a question.
        let p = ClaudeTranscriptParser()
        for e in p.parse(line: #"{"type":"assistant","sessionId":"S1","message":{"id":"z9","model":"m","content":[{"type":"text","text":"Tests pass. Want me to open a PR?"}]}}"#, fallbackSession: "S1") { store.apply(e) }
        store.apply(hook("Stop")!)
        s = store.sessions["S1"]!
        sp = Speech.make(s, hookPending: false)
        check(sp.mood == .question && sp.needsAnswer && sp.text == "Want me to open a PR?", "a turn ending on a question asks you just the question (got \(sp.mood), \(sp.text))")
        check(sp.choices.map(\.label) == ["Yes", "No"], "yes/no offered for a trailing question")
        check(s.wantsYou && !s.state.needsAttention, "trailing question wants you without changing state")
        store.tick(now: s.stateSince.addingTimeInterval(300)) { _ in true }
        check(store.sessions["S1"]!.state == .done, "a question left on the table doesn't doze off")
        check(Session.endsWithQuestion("Shall I **ship it?**\n") && !Session.endsWithQuestion("Shipped. Done."), "trailing-question detection")
        check(sp.steps(forText: "  ") == nil, "blank reply sends nothing")
        store.apply(hook("UserPromptSubmit", ["prompt": "yes"])!)
        check(store.sessions["S1"]!.lastMessage == nil, "new prompt clears the old reply")
        check(Speech.typeable("a\u{1b}[2Jb\r\nc") == "a[2Jb c", "escape sequences can't be typed")
        let attached = Speech.withFiles("look at this", paths: ["/Users/me/Shot 1 (2).png", "/tmp/a.txt"])
        check(attached == #"look at this /Users/me/Shot\ 1\ \(2\).png /tmp/a.txt"#, "attachments go out as escaped paths (got \(attached))")
        check(Speech.withFiles("", paths: ["/tmp/x.png"]) == "/tmp/x.png", "a file alone is a valid reply")
        check(Speech(mood: .question, headline: "", text: "", choices: [], textReply: .keys(prefix: []), placeholder: "", token: "t")
                .steps(forText: attached)?.contains(.text(attached)) == true, "escaped paths survive typing cleanup")

        // Where a session runs.
        check(SessionOrigin.classify(entrypoint: "cli", hasTTY: true, hostBundleID: "com.googlecode.iterm2", hostName: "iTerm2") == .terminal("iTerm"), "iTerm session is a terminal one")
        check(SessionOrigin.classify(entrypoint: "sdk-cli", hasTTY: true, hostBundleID: "com.apple.Terminal", hostName: nil) == .background, "scripted run is background")
        check(SessionOrigin.classify(entrypoint: "cli", hasTTY: false, hostBundleID: "com.todesktop.230313mzl4w4u92", hostName: "Cursor") == .editor("Cursor"), "Cursor session is an editor one")
        check(SessionOrigin.classify(entrypoint: "codex_vscode", hasTTY: false, hostBundleID: nil, hostName: nil) == .editor("VS Code"), "Codex VS Code originator")
        check(SessionOrigin.classify(entrypoint: "remote", hasTTY: true, hostBundleID: "com.apple.Terminal", hostName: nil) == .remote, "remote-driven session")
        check(SessionOrigin.classify(entrypoint: nil, hasTTY: false, hostBundleID: nil, hostName: nil) == nil, "unknown origin stays unknown")
        let remoteLine = #"{"type":"user","sessionId":"R1","entrypoint":"cli","promptSource":"remote_control","message":{"role":"user","content":"hi"}}"#
        check(ClaudeTranscriptParser().parse(line: Substring(remoteLine), fallbackSession: "R1").first?.entrypoint == "remote", "a prompt from a phone or browser marks the session remote")

        // Codex assistant text.
        let cp = CodexRolloutParser()
        let ce = cp.parse(line: #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done."}]}}"#, fallbackSession: "C9")
        check(ce.first?.message == "Done.", "codex assistant message")
    }

    static func summaries() {
        check(Summary.toolAsk("Bash", ["command": "npm test", "description": "Run the test suite"]) == "I want to run the test suite.", "bash uses Claude's own description")
        check(Summary.toolAsk("Bash", ["command": "git push origin main"]) == "I want to run git push.", "bash without description gets a gist (got \(Summary.toolAsk("Bash", ["command": "git push origin main"])))")
        check(Summary.toolAsk("Bash", ["command": "rm -rf build"]) == "I want to delete build.", "rm gist")
        check(Summary.toolAsk("Edit", ["file_path": "/a/b/Models.swift"]) == "I want to edit Models.swift.", "edit summary")
        check(Summary.toolAsk("WebFetch", ["url": "https://docs.example.com/x"]) == "I want to open a page on docs.example.com.", "fetch summary")
        check(Summary.toolAsk("mcp__github__create_issue", [:]).contains("create issue"), "mcp summary")
        let reply = "## Summary\n\nDone.\n\nI fixed the flaky login test by waiting for the token. Also bumped the timeout.\n\n- `Auth.swift`: retry\n\nWant me to open a PR?"
        check(Summary.firstSentence(reply) == "I fixed the flaky login test by waiting for the token.", "first useful sentence, markdown stripped (got \(Summary.firstSentence(reply)))")
        check(Summary.ask(reply) == "Want me to open a PR?", "ask picks the question")
        check(Summary.askFromLabel("Bash rm -rf build && make") == "I want to delete build.", "label fallback (got \(Summary.askFromLabel("Bash rm -rf build && make")))")
        check(Summary.askFromLabel("Edit Models.swift") == "I want to edit Models.swift.", "label fallback for edits")
        check(Summary.firstSentence("Updated v1.2 in file.swift today. Next.") == "Updated v1.2 in file.swift today.", "dots inside words don't split")
    }

    /// The bug: a parallel tool call or a subagent's tool events in the same session used to cancel a
    /// waiting approval and knock the cat out of "asking", so Allow went nowhere.
    static func styling() {
        let dir = NSTemporaryDirectory() + "agentcats-style-\(getpid())"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let style = CatStyle(file: dir + "/styles.json")
        check(style.accessory(for: "Miso") == nil, "no accessory by default")
        style.set("crown", for: "Miso")
        check(CatStyle(file: dir + "/styles.json").accessory(for: "Miso") == "crown", "accessory is saved between launches")
        style.set("nonsense", for: "Miso")
        check(style.accessory(for: "Miso") == nil, "unknown accessory is ignored")
        let roster = CatRoster(file: dir + "/cats.json")
        var s = Session(id: "x", agent: .claude, at: Date()); s.cwd = "/p/demo"
        roster.setCat("Oreo", for: s)
        check(CatRoster(file: dir + "/cats.json").cat(for: s, taken: []) == "Oreo", "chosen cat is kept for the project")
        check(CatRoster(file: dir + "/cats.json").cat(for: s, taken: ["Oreo"]) != "Oreo", "chosen cat yields when already taken")
    }

    static func approvalHolding() {
        let m = Monitor()
        m.acceptsApprovals = true
        let req: [String: Any] = ["_agent": "claude", "hook_event_name": "PermissionRequest", "_waitForDecision": true,
                                  "session_id": "P1", "cwd": "/tmp/p", "tool_name": "Bash",
                                  "tool_input": ["command": "make deploy", "description": "Deploy the site"]]
        m.queue.sync {
            m.ingestHook(req)
            let reply = HookReply()
            m.approvals.add(req, reply: reply)
            m.syncApproval("P1")
            var s = m.store.sessions["P1"]!
            check(s.state == .permission && s.awaitingApproval && s.ask == "I want to deploy the site.", "approval sets ask (got \(s.ask ?? "nil"))")
            let token = Speech.token(s)
            // A parallel Read runs and finishes while we wait.
            m.ingestHook(["_agent": "claude", "hook_event_name": "PreToolUse", "session_id": "P1", "tool_name": "Read", "tool_input": ["file_path": "/tmp/p/a"]])
            m.ingestHook(["_agent": "claude", "hook_event_name": "PostToolUse", "session_id": "P1", "tool_name": "Read", "tool_input": ["file_path": "/tmp/p/a"]])
            s = m.store.sessions["P1"]!
            check(reply.pending && m.approvals.requests.count == 1, "other tool calls don't cancel the waiting approval")
            check(s.state == .permission && Speech.token(s) == token, "cat keeps asking through parallel tool traffic")
            check(Speech.make(s, hookPending: true).text == "I want to deploy the site.", "bubble says the summary")
            let id = m.approvals.requests[0].id
            check(m.resolveApproval(id, decision: .allow), "allow reaches the waiting hook")
            s = m.store.sessions["P1"]!
            check(s.state == .working && !s.awaitingApproval, "allowed request moves on")
            let out = reply.response()?["hookSpecificOutput"] as? [String: Any]
            check((out?["decision"] as? [String: Any])?["behavior"] as? String == "allow", "hook got allow")

            // Answered in the terminal: the same tool finishing releases it.
            let r2 = HookReply()
            m.ingestHook(req); m.approvals.add(req, reply: r2); m.syncApproval("P1")
            m.ingestHook(["_agent": "claude", "hook_event_name": "PostToolUse", "session_id": "P1", "tool_name": "Bash",
                          "tool_input": ["command": "make deploy", "description": "Deploy the site"]])
            check(!r2.pending && m.approvals.requests.isEmpty && !m.store.sessions["P1"]!.awaitingApproval, "matching tool end releases the request")

            // A background job waking the agent mid-question must not drop the Allow.
            let r3 = HookReply()
            m.ingestHook(req); m.approvals.add(req, reply: r3); m.syncApproval("P1")
            m.ingestHook(["_agent": "claude", "hook_event_name": "UserPromptSubmit", "session_id": "P1",
                          "prompt": "<task-notification>build finished</task-notification>"])
            check(r3.pending && m.approvals.requests.count == 1, "an injected wake-up keeps the waiting approval")
            let kept = m.store.sessions["P1"]!
            check(kept.state == .permission && kept.awaitingApproval, "the cat is still asking after a wake-up (got \(kept.state))")
            check(Speech.make(kept, hookPending: true).choices.contains { $0.label == "Allow" }, "Allow is still offered after a wake-up")
            m.ingestHook(["_agent": "claude", "hook_event_name": "UserPromptSubmit", "session_id": "P1", "prompt": "never mind"])
            check(!r3.pending && m.approvals.requests.isEmpty, "a prompt you typed releases it")
        }
    }

    static func workHistory() {
        let store = SessionStore()
        store.apply(hook("UserPromptSubmit", ["prompt": "fix the login bug"])!)
        store.apply(hook("PreToolUse", ["tool_name": "Edit", "tool_use_id": "t1", "tool_input": ["file_path": "/x/Auth.swift"]])!)
        store.apply(hook("PreToolUse", ["tool_name": "Bash", "tool_use_id": "t2", "tool_input": ["command": "swift test", "description": "Run the tests"]])!)
        // The transcript sees the same calls; they count once.
        let p = ClaudeTranscriptParser()
        for e in p.parse(line: #"{"type":"assistant","sessionId":"S1","message":{"id":"m1","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/x/Auth.swift"}},{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"swift test"}}]}}"#, fallbackSession: "S1") { store.apply(e) }
        store.apply(hook("Stop", ["last_assistant_message": "Fixed the login bug by refreshing the token first. All tests pass."])!)
        let t = store.sessions["S1"]!.tasks
        check(t.count == 1 && t[0].prompt == "fix the login bug", "task recorded with prompt")
        check(t[0].files == ["Auth.swift"] && t[0].commands == 1 && t[0].steps == ["run the tests"], "work counted once (got \(t[0].files) \(t[0].commands) \(t[0].steps))")
        check(t[0].outcome == "Fixed the login bug by refreshing the token first. All tests pass.", "outcome summary (got \(t[0].outcome ?? "nil"))")
        check(t[0].endedAt != nil && t[0].tally == "changed 1 file · ran 1 command", "tally (got \(t[0].tally))")
        store.apply(hook("UserPromptSubmit", ["prompt": "now add a test"])!)
        check(store.sessions["S1"]!.tasks.count == 2, "next prompt starts a new task")
        // Harness wake-ups (background job results, helper hand-backs) continue the task.
        store.apply(hook("Stop", [:])!)
        store.apply(hook("UserPromptSubmit", ["prompt": "<task-notification> <task-id>a82</task-id> <output-file>/tmp/x</output-file></task-notification>"])!)
        let s1 = store.sessions["S1"]!
        check(s1.tasks.count == 2 && s1.tasks[1].prompt == "now add a test" && s1.tasks[1].endedAt == nil,
              "injected prompt continues the task (got \(s1.tasks.map(\.prompt)))")
        check(Summary.isInjected("<agent-message from=\"a75\"> [Subagent hand-back]") && !Summary.isInjected("<3 this") && !Summary.isInjected("fix it"),
              "injected prompt detection")
        check(Summary.gist("[Image #1] the widget is broken,\nsometimes the bubble is missing. Also other stuff here that goes on and on for a while.")
              == "the widget is broken, sometimes the bubble is missing", "gist drops placeholders and joins lines (got \(Summary.gist("[Image #1] the widget is broken,\nsometimes the bubble is missing. Also other stuff here that goes on and on for a while.")))")
        check(Summary.gist("[Image #2]") == "(an image you shared)", "image-only prompt gist")
        check(Summary.gist("<system-reminder>ignore</system-reminder> redo the thinking and research") == "redo the thinking and research", "gist drops tag blocks")
    }

    static func queueing() {
        // A busy cat sums up what it's on, and queues what you type.
        var s = Session(id: "Q1", agent: .claude, at: Date())
        s.state = .working; s.ask = "I want to run the test suite."; s.activity = "Bash npm test"
        var task = WorkTask(prompt: "build the new checkout page\nand make it fast", startedAt: Date())
        task.files = ["Checkout.tsx", "cart.ts"]; task.commands = 3
        s.tasks = [task]
        var sp = Speech.make(s, hookPending: false)
        check(sp.text == "Working on \u{201C}build the new checkout page and make it fast\u{201D}. I\u{2019}m running the test suite.",
              "working summary: request and current step (got \(sp.text))")
        check(sp.detail == "changed 2 files · ran 3 commands", "working tally as small print (got \(sp.detail ?? "nil"))")
        check(sp.headline == "Working on it" && sp.textReply == .queue, "working bubble queues what you type")
        check(sp.steps(forText: "hi") == nil, "queued text is never typed straight away")
        check(Speech.make(s, hookPending: false, canType: false).textReply == nil, "no queue when the terminal can't be typed into")
        var err = s; err.state = .error; err.activity = "API error"
        check(Speech.make(err, hookPending: false).textReply == .keys(prefix: []), "an error still takes a typed reply")
        s.state = .thinking
        check(Speech.make(s, hookPending: false).text.hasSuffix("Thinking about the next step."), "thinking summary")
        // Click-for-status: what it's on now, what it just did, files, plain words.
        var live = WorkTask(prompt: "fix the login bug", startedAt: Date().addingTimeInterval(-130))
        live.record(tool: "Read", files: [], ask: "I want to read Login.swift.")
        live.record(tool: "Edit", files: ["/x/Login.swift"], ask: "I want to edit Login.swift.")
        live.record(tool: "Bash", files: [], ask: "I want to run the tests.")
        var ls = Session(id: "Q2", agent: .claude, at: Date())
        ls.state = .working; ls.ask = "I want to run the tests."; ls.tasks = [live]
        let w = Speech.make(ls, hookPending: false)
        check(w.text.hasSuffix("I\u{2019}m running the tests."), "working text is present tense (got \(w.text))")
        check(w.points.first == "Just before: editing Login.swift, then reading Login.swift", "recent steps listed (got \(w.points))")
        check(w.points.contains("Changed Login.swift") && w.points.contains { $0.hasPrefix("Busy for") }, "files and time shown (got \(w.points))")
        check(Summary.commandGist("python3 - <<'EOF'\nprint(1)\nEOF") == "run a Python script", "python heredoc is a script, not 'python3 -'")
        let roster = CatRoster(file: nil)
        var ra = Session(id: "RA", agent: .claude, at: Date()); ra.cwd = "/x/same"
        var rb = Session(id: "RB", agent: .claude, at: Date()); rb.cwd = "/x/same"
        let first = roster.assign([ra, rb]), flipped = roster.assign([rb, ra])
        check(first["RA"] != first["RB"] && flipped == first, "two cats from one folder keep their names when the order flips (\(first) vs \(flipped))")
        check(Summary.commandGist("cd /private/tmp/some/long/folder && swift build -c release") == "run swift build", "setup steps skipped (got \(Summary.commandGist("cd /private/tmp/some/long/folder && swift build -c release")))")
        check(Summary.commandGist("python3 build.py --fast") == "run build.py", "python script named")
        check(Summary.progressive("I want to look for files matching \u{201C}x\u{201D}.") == "looking for files matching \u{201C}x\u{201D}", "progressive wording")
        check(Summary.progressive("I want to say hello.") == "saying hello" && Summary.progressive("I want to plot the data.") == "plotting the data"
              && Summary.progressive("I want to tweak it.") == "tweaking it", "progressive wording: any verb")
        s.tasks = []; s.state = .working; s.ask = nil
        sp = Speech.make(s, hookPending: false)
        check(sp.text == "Busy with Bash npm test." && sp.detail == "Bash npm test", "working without a task falls back to the activity (got \(sp.text))")

        // The queue: in order, one delivery per turn end, never mid-turn or over a question.
        var q = MessageQueue()
        let m1 = q.add("first  thing\n", to: "Q1")!, m2 = q.add("second", to: "Q1")!
        check(q.add("   ", to: "Q1") == nil, "empty messages aren't queued")
        check(q.list("Q1").map(\.text) == ["first  thing", "second"] && m1.id != m2.id, "queue keeps order, text made typeable")
        check(q.counts == ["Q1": 2], "queued counts")
        s.state = .working
        check(q.next(for: s) == nil, "nothing is sent while it works")
        for st in [CatState.thinking, .permission, .question, .error, .gone] {
            s.state = st; check(q.next(for: s) == nil, "nothing is sent while \(st)")
        }
        s.state = .done; s.lastMessage = "Tests pass. Want me to open a PR?"; s.stateSince = Date()
        check(q.next(for: s) == nil, "a question holds the queue until you answer")
        s.lastMessage = "All done."
        check(q.next(for: s) == m1, "turn end sends the first message")
        q.markAttempt(s)
        check(q.next(for: s) == nil, "one attempt per turn end")
        q.allowRetry("Q1")
        check(q.next(for: s) == m1, "Send now retries the same turn end")
        q.markAttempt(s); q.remove(m1.id, from: "Q1")
        check(q.next(for: s) == nil, "the next message waits for the next turn")
        s.state = .working; s.stateSince = Date().addingTimeInterval(1)
        s.state = .idle; s.stateSince = Date().addingTimeInterval(2)
        check(q.next(for: s) == m2, "next turn end sends the next message")
        q.remove(m2.id, from: "Q1")
        check(q.counts.isEmpty && q.list("Q1").isEmpty, "empty after delivery")
        _ = q.add("x", to: "gone"); q.prune(keeping: ["Q1"])
        check(q.list("gone").isEmpty, "queues of ended sessions are dropped")
        for i in 0..<MessageQueue.limit { _ = q.add("m\(i)", to: "Q1") }
        check(q.add("one too many", to: "Q1") == nil, "queue is capped")
    }

    static func voice() {
        let ch: [Speech.Choice] = [.init(label: "Allow", reply: .hook(allow: true)), .init(label: "Deny", reply: .hook(allow: false)), .init(label: "In terminal", reply: .handoff)]
        check(VoiceCommand.match("Allow.", in: ch, startedOn: "T1", current: "T1")?.label == "Allow", "voice: 'Allow.' presses Allow")
        check(VoiceCommand.match("  deny it ", in: ch, startedOn: "T1", current: "T1")?.label == "Deny", "voice: 'deny it' presses Deny")
        check(VoiceCommand.match("Don\u{2019}t allow", in: ch, startedOn: "T1", current: "T1")?.label == "Deny", "voice: curly apostrophe still denies")
        check(VoiceCommand.match("please allow the build to run", in: ch, startedOn: "T1", current: "T1") == nil, "voice: a sentence is not a command")
        check(VoiceCommand.match("allow and delete everything", in: ch, startedOn: "T1", current: "T1") == nil, "voice: allow plus extra words is not a command")
        check(VoiceCommand.match("allow", in: ch, startedOn: "T1", current: "T2") == nil, "voice: a new request arrived while talking, so nothing is pressed")
        check(VoiceCommand.match("allow", in: ch, startedOn: nil, current: nil) == nil, "voice: no token, no press")
        check(VoiceCommand.match("allow", in: [], startedOn: "T1", current: "T1") == nil, "voice: no buttons, no command")
    }

    static func connector() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("ac-share-\(UUID().uuidString)")
        let root = tmp.appendingPathComponent("share"), out = tmp.appendingPathComponent("outside")
        try? fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        try? "hello".write(to: root.appendingPathComponent("src/a.txt"), atomically: true, encoding: .utf8)
        try? "SECRET".write(to: out.appendingPathComponent("s.txt"), atomically: true, encoding: .utf8)
        try? "KEY=1".write(to: root.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try? fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: out)
        defer { try? fm.removeItem(at: tmp) }
        check(SharedFiles.read("src/a.txt", in: root) == "hello", "share: reads a file inside the folder")
        check(SharedFiles.read("../outside/s.txt", in: root).hasPrefix("Not allowed"), "share: ../ escape refused")
        check(SharedFiles.read("link/s.txt", in: root).hasPrefix("Not allowed"), "share: symlink escape refused")
        check(SharedFiles.read(".env", in: root).hasPrefix("Not allowed"), "share: .env refused")
        check(!SharedFiles.list("", in: root).contains(".env"), "share: listing hides dotfiles")
        check(SharedFiles.read("/etc/passwd", in: root).hasPrefix("Not allowed") || SharedFiles.read("/etc/passwd", in: root) == "Can't open that file.", "share: absolute path stays inside")

        var allowed = false, answered: [String] = [], queued: [String] = []
        let backend = ControlBackend(cats: { [["name": "Miso"]] }, requests: { [["request_id": "R1"]] },
            answer: { id, allow, done in answered.append("\(id):\(allow)"); done("ok") },
            queue: { cat, text in queued.append("\(cat):\(text)"); return "Queued." },
            canAnswer: { allowed }, shareRoot: { root })
        let rpc = ControlRPC(backend: backend, token: "tok")
        func req(_ path: String, host: String = "127.0.0.1:47831", headers: [String: String] = [:]) -> ControlHTTP.Request {
            var h = ["host": host]; for (k, v) in headers { h[k] = v }
            return .init(method: "POST", path: path, headers: h, body: Data())
        }
        check(rpc.authorize(req("/mcp/tok")) == nil, "connector: right link accepted")
        check(rpc.authorize(req("/mcp/nope")) == 401, "connector: wrong link refused")
        check(rpc.authorize(req("/mcp/tok", headers: ["origin": "https://evil.example"])) == 403, "connector: browser origin refused")
        check(rpc.authorize(req("/mcp/tok", host: "evil.example")) == 403, "connector: foreign host header refused")
        check(rpc.authorize(req("/mcp", headers: ["authorization": "Bearer tok"])) == nil, "connector: bearer token accepted")

        func rpcCall(_ json: String) -> [String: Any]? {
            var result: [String: Any]?
            rpc.handle(Data(json.utf8)) { d in result = d.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
            return result
        }
        check(rpcCall(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)?["result"] != nil, "connector: initialize answers")
        check(rpcCall(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil, "connector: notification gets no body")
        let tools = ((rpcCall(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        check(tools.count == 6, "connector: six tools listed")
        let refused = rpcCall(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"answer_request","arguments":{"request_id":"R1","decision":"allow"}}}"#)
        check(answered.isEmpty && ((refused?["result"] as? [String: Any])?["isError"] as? Bool) == true, "connector: cannot answer until the user turns it on")
        allowed = true
        _ = rpcCall(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"answer_request","arguments":{"request_id":"R1","decision":"deny"}}}"#)
        check(answered == ["R1:false"], "connector: answers once the user allowed it")
        _ = rpcCall(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"queue_message","arguments":{"cat":"Miso","text":"then add tests"}}}"#)
        check(queued == ["Miso:then add tests"], "connector: queues a message for a cat")
        switch ControlHTTP.parse(Data("POST /mcp/tok HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 4\r\n\r\nab".utf8)) {
        case .incomplete: check(true, "connector: waits for the rest of the body")
        default: check(false, "connector: waits for the rest of the body")
        }
    }

    static func staleCats() {
        let store = SessionStore(); let now = Date()
        func session(_ id: String, ago: TimeInterval, kind: AgentEvent.Kind = .prompt) {
            var e = AgentEvent(agent: .claude, sessionId: id, kind: kind, source: .log, time: now.addingTimeInterval(-ago))
            e.cwd = "/tmp/\(id)"; store.apply(e)
        }
        session("old", ago: 3600); session("fresh", ago: 30)
        store.tick(now: now) { _ in nil }
        check(store.sessions["old"] == nil, "cats: a finished background run with no process is dropped")
        check(store.sessions["fresh"] != nil, "cats: a just-active session stays")
        session("asking", ago: 3600, kind: .permission)
        store.tick(now: now) { _ in nil }
        check(store.sessions["asking"] != nil, "cats: a cat that needs you is never dropped for being quiet")
    }

    static func richSpeech() {
        let msg = """
        I rendered three pixel mockups. Open `/private/tmp/art/options.png` to compare them.

        - **A, Phosphor desk:** each cat sits at a tiny CRT and the screen shows its state.
        - **B, Riso stickers:** cats as die-cut stickers on a cyan ground.
        - **C, Night ledge:** cats on a rooftop under a radio dish.
        - **D, Plain:** the current look with new colours.

        Which one should I build?
        """
        let d = Summary.digest(msg)
        check(d.lead == "I rendered three pixel mockups.", "digest: lead is the first real sentence")
        check(d.need == "Which one should I build?", "digest: the ask is the last question")
        check(d.points.count == 3 && d.points.first?.hasPrefix("A, Phosphor") == true && d.points.last?.hasPrefix("D, Plain") == true,
              "digest: points are spread across the whole list (first, middle, last)")
        let plain = Summary.digest("Tests pass now. I fixed the parser and the build is clean. 12 files changed. Let me know if you want it committed.")
        check(plain.need == "Let me know if you want it committed.", "digest: a request without a question mark is still found")
        check(plain.points.contains { $0.contains("12 files") }, "digest: result sentences become points when there is no list")

        let t = OpenTargets.find(in: msg, cwd: "/Users/x/proj", home: "/Users/x", exists: { $0 == "/private/tmp/art/options.png" })
        check(t.count == 1 && t[0].auto && t[0].name == "options.png", "open: a path the reply asks you to open is opened automatically")
        let quiet = OpenTargets.find(in: "The log is at /Users/x/out/run.log now.", cwd: "", home: "/Users/x", exists: { _ in true })
        check(quiet.count == 1 && !quiet[0].auto, "open: no 'open/see' wording means a button, not an auto-open")
        let rel = OpenTargets.find(in: "Please look at `docs/images/logo.png`.", cwd: "/Users/x/proj", home: "/Users/x", exists: { $0 == "/Users/x/proj/docs/images/logo.png" })
        check(rel.first?.path == "/Users/x/proj/docs/images/logo.png" && rel.first?.auto == true, "open: a relative path resolves against the session folder")
        check(OpenTargets.find(in: "open /Users/x/ghost.png", cwd: "", home: "/Users/x", exists: { _ in false }).isEmpty, "open: files that don't exist are ignored")
        check(OpenTargets.find(in: "please run /Users/x/bin/setup.sh", cwd: "", home: "/Users/x", exists: { _ in true }).isEmpty, "open: scripts are never offered")
        let sys = OpenTargets.find(in: "open /etc/hosts.png", cwd: "", home: "/Users/x", exists: { _ in true })
        check(sys.first?.auto == false, "open: files outside your home and /tmp are never auto-opened")
        let hidden = OpenTargets.find(in: "open /Users/x/.ssh/shot.png", cwd: "", home: "/Users/x", exists: { _ in true })
        check(hidden.first?.auto == false, "open: hidden or secret folders are never auto-opened")
        let url = OpenTargets.find(in: "See https://example.com/page for details.", cwd: "", home: "/Users/x", exists: { _ in false })
        check(url.count == 1 && url[0].isURL && !url[0].auto, "open: links get a button, never an auto-open")

        Speech.fileExists = { $0 == "/private/tmp/art/options.png" }
        defer { Speech.fileExists = { FileManager.default.fileExists(atPath: $0) } }
        var s = Session(id: "R1", agent: .claude, at: Date()); s.cwd = "/Users/x/proj"; s.state = .done; s.lastMessage = msg
        let sp = Speech.make(s, hookPending: false)
        check(sp.mood == .question && sp.text == "Which one should I build?", "speech: the bubble leads with the question")
        check(sp.lead == "I rendered three pixel mockups." && sp.points.count == 3, "speech: context and findings come along")
        check(sp.autoOpen == ["/private/tmp/art/options.png"], "speech: the file to open is carried on the bubble")
        check(sp.choices.contains { $0.reply == .open("/private/tmp/art/options.png") }, "speech: an Open button is offered too")
    }
}



