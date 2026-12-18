import AppKit
import Combine
import SwiftUI

/// Owns the one speech bubble on screen: which cat is talking, when cats speak on their own,
/// where the bubble sits, and how replies reach the agent.
final class BubbleController {
    struct Env {
        /// Screen rect of a visible cat, nil when it isn't on screen (room tucked away, in the basket).
        var catRect: (String) -> NSRect?
        /// The waiting hook approval for a session, if any.
        var pendingApproval: (String) -> PendingApproval?
        /// Resolves a hook approval; calls back with whether the hook was still waiting.
        var decide: (PendingApproval, ApprovalProtocol.Decision, String?, @escaping (Bool) -> Void) -> Void
        var hop: (String) -> Void
        var reduceMotion: () -> Bool
        /// A soft sound when a cat speaks up on its own to ask you something.
        var chime: () -> Void = {}
        /// Queued-message counts per session changed (for the badges on the cats).
        var queued: ([String: Int]) -> Void = { _ in }
    }

    let model = BubbleModel()
    private let panel = BubblePanel()
    private let host: FirstClickHostingView<BubbleView>
    private let env: Env

    private var entries: [String: CatTreeView.Entry] = [:]
    private(set) var sessionID: String?
    private var auto = false                     // opened by the cat itself, not by a click
    private var spoken: [String: String] = [:]   // session -> token it last spoke up about
    private var queue: [String] = []             // sessions waiting for their turn to speak
    private var pendingClose: DispatchWorkItem?
    private var placeQueued = false
    private var watch: AnyCancellable?
    private var targets: [String: (pid: Int32?, tty: String?, ok: Bool, app: String?)] = [:]
    /// Unsent text and files per cat, so closing a bubble (or clicking elsewhere) never loses them.
    private var drafts: [String: (text: String, files: [URL])] = [:]
    private let started = Date()
    private var chimed = Set<String>()           // tokens already announced with a sound
    private var fadeGen = 0
    private var capturing = false                // a screenshot is being taken; its clicks aren't "elsewhere"
    private var autoOpened = Set<String>()       // moments whose files were already opened
    private var outbox = MessageQueue()          // messages left for busy agents
    private var outboxNote: [String: String] = [:]   // why the last queued delivery failed, per session
    private var delivering = false
    private var retryQueued = false

    init(env: Env) {
        self.env = env
        host = FirstClickHostingView(rootView: BubbleView(model: model))
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        panel.contentView = host
        // × and Esc mean "not here": a waiting permission request goes back to the terminal's prompt.
        panel.onEscape = { [weak self] in self?.close(release: true) }
        model.onClose = { [weak self] in self?.close(release: true) }
        model.onChoice = { [weak self] c in self?.perform(c.reply, text: nil) }
        model.onSendText = { [weak self] t in self?.sendText(t) }
        model.onOpenTerminal = { [weak self] in self?.openTerminal() }
        model.onEndSession = { [weak self] in
            guard let self, let id = self.sessionID, let e = self.entries[id] else { return }
            self.close(release: true)
            SessionEnder.confirmAndEnd(e.session, cat: e.cat)
        }
        model.onNext = { [weak self] in self?.showNext() }
        model.onChooseFiles = { [weak self] in self?.chooseFiles() }
        model.onScreenshot = { [weak self] in self?.takeScreenshot() }
        model.onPasteImage = { [weak self] in
            guard let self, let url = Attachments.saveClipboardImage() else { return }
            self.attach([url])
        }
        model.onAddFiles = { [weak self] urls in self?.attach(urls) }
        model.onUnqueue = { [weak self] mid in
            guard let self, let id = self.sessionID else { return }
            self.outbox.remove(mid, from: id)
            self.syncQueue()
        }
        model.onSendQueuedNow = { [weak self] in
            guard let self, let id = self.sessionID else { return }
            self.outbox.allowRetry(id)
            self.outboxNote[id] = nil
            self.deliverQueued()
            self.syncQueue()
        }
        DispatchQueue.global(qos: .utility).async { Attachments.cleanUp() }
        // Content grows or shrinks (status line, "Sent", wrapped buttons): refit once per run loop.
        watch = model.objectWillChange.sink { [weak self] _ in self?.queuePlace() }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.nagIfIgnored() }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        nagTimer = t
    }

    private var nagTimer: Timer?
    private var nagged: [String: (token: String, count: Int, at: Date)] = [:]

    /// A cat that has been waiting on you for a while (a permission you haven't answered, a question)
    /// meows again and speaks up again, up to three times, so a missed first meow doesn't stall the agent.
    private func nagIfIgnored() {
        let now = Date()
        nagged = nagged.filter { entries[$0.key] != nil }
        for e in entries.values {
            let s = e.session
            guard s.state == .permission || (s.state == .question && s.question != nil) else { nagged[s.id] = nil; continue }
            let token = Speech.token(s)
            var n = nagged[s.id]
            if n?.token != token { n = (token, 0, max(s.stateSince, started)) }
            guard let cur = n, cur.count < 3, now.timeIntervalSince(cur.at) >= 45 else { nagged[s.id] = n; continue }
            nagged[s.id] = (token, cur.count + 1, now)
            // Already looking at it, with the keyboard here: nothing to add.
            if sessionID == s.id, panel.isVisible, panel.isKeyWindow { continue }
            StartupLog.write("Reminder \(cur.count + 1) for \(s.id.prefix(8)): still waiting on you")
            env.chime()
            if sessionID != s.id { spoken[s.id] = nil; considerSpeaking(s); speakNext(); updateWaiting() }
        }
    }

    var isOpen: Bool { sessionID != nil }

    // MARK: clicks

    /// Single click toggles the bubble at once. A double-click is two of these plus `doubleClick`:
    /// the first toggles, the second reopens, so the bubble never flickers and is still there when you return.
    func click(_ session: Session) {
        if sessionID == session.id { close() } else { open(session.id, auto: false) }
    }

    /// Menu item: open the bubble without toggling it off.
    func toggleNow(_ session: Session) {
        if sessionID == session.id { close() } else { open(session.id, auto: false) }
    }

    /// Double-click: make sure the bubble is up, then jump to the terminal. The bubble stays.
    func doubleClick(_ session: Session) {
        // The first click of the pair may have just closed this bubble; bring it straight back.
        if sessionID != session.id { open(session.id, auto: false) } else { showPanel(key: false) }
        UserDefaults.standard.set(true, forKey: "bubbleDoubleClickLearned")
        model.showHint = false
        TerminalJump.open(session)
    }

    /// A click in another app. Returns true when the bubble handled it (the room should stay put).
    func outsideClick() -> Bool {
        guard isOpen else { return false }
        if capturing { return true }
        // Questions stay until answered; everything else gets out of the way.
        if model.speech?.needsAnswer == true, model.status != .sent { return true }
        // Half-written messages stay up, so you can check something in the terminal and come back.
        if !model.draft.isEmpty || !model.attachments.isEmpty || model.status == .sending { return true }
        close(dismissed: false)
        return true
    }

    // MARK: opening and closing

    /// - dismissed: you closed it on purpose (×, Esc, click). Otherwise an unanswered question will
    ///   speak up again when its cat is next on screen.
    /// - release: hand a waiting permission request back to the terminal. Only × and Esc do this;
    ///   clicking the cat, tucking the room or the bubble closing on its own keep the request here,
    ///   so Allow still works when the bubble comes back (or from the dashboard).
    func close(dismissed: Bool = true, release: Bool = false) {
        if let id = sessionID, !dismissed, model.speech?.needsAnswer == true, model.status != .sent {
            spoken[id] = nil
        }
        model.dictation.cancel()
        pendingClose?.cancel(); pendingClose = nil
        if release, let id = sessionID { releaseHook(id) }
        saveDraft()
        sessionID = nil
        fadeOut()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isOpen else { return }
            // Anything that changed while this bubble was up gets its turn now.
            for e in self.entries.values { self.considerSpeaking(e.session) }
            self.speakNext()
        }
    }

    /// A permission request still waiting on this bubble goes back to the terminal's own prompt,
    /// so closing the bubble never leaves Claude stuck waiting for the cat.
    private func releaseHook(_ id: String) {
        guard model.speech?.textReply == .hookDeny, model.status != .sent, model.status != .sending,
              let request = env.pendingApproval(id) else { return }
        env.decide(request, .handoff, nil) { _ in }
    }

    private func open(_ id: String, auto: Bool) {
        guard let entry = entries[id], env.catRect(id) != nil else { return }
        pendingClose?.cancel(); pendingClose = nil
        if sessionID != id {
            model.dictation.cancel()
            saveDraft()
            let d = drafts[id]
            model.draft = d?.text ?? ""; model.attachments = d?.files ?? []
        }
        sessionID = id
        self.auto = auto
        queue.removeAll { $0 == id }
        spoken[id] = Speech.token(entry.session)
        model.status = .idle
        model.cat = entry.cat
        model.reduceMotion = env.reduceMotion()
        model.speech = speech(for: entry.session)
        if let sp = model.speech, sp.mood == .permission, !sp.choices.contains(where: { $0.label == "Allow" }) {
            let t = target(entry.session)
            StartupLog.write("Permission bubble for \(id.prefix(8)) has no Allow: tty=\(entry.session.tty ?? "none") app=\(t.app ?? "unknown") canType=\(t.ok)")
        } else if let sp = model.speech, sp.mood == .permission, env.pendingApproval(id) == nil {
            StartupLog.write("Permission bubble for \(id.prefix(8)) is typing-based: no hook request is being held")
        }
        // The cat opens what it is pointing you to, once per moment, and only when it spoke up on its own.
        if auto, Opener.autoOpenEnabled, let sp = model.speech, !sp.autoOpen.isEmpty, autoOpened.insert(sp.token).inserted {
            sp.autoOpen.forEach(Opener.open)
            model.openedNames = sp.autoOpen.map { ($0 as NSString).lastPathComponent }
            model.openedToken = sp.token
            StartupLog.write("Cat opened \(model.openedNames.joined(separator: ", "))")
        }
        syncQueue()
        // The hint teaches double-click on your own clicks only, and goes away once you've used it.
        let hints = UserDefaults.standard.integer(forKey: "bubbleHintsShown")
        let learned = UserDefaults.standard.bool(forKey: "bubbleDoubleClickLearned")
        model.showHint = !auto && !learned && hints < 4 && model.speech?.mood != .error
        if model.showHint { UserDefaults.standard.set(hints + 1, forKey: "bubbleHintsShown") }
        // A click means "I want to answer", so the cursor goes in the field. A bubble the cat opened
        // itself never takes the keyboard from whatever you are typing in.
        model.focusField = !auto && model.speech?.textReply != nil
        updateWaiting()
        model.generation += 1
        placeNow()
        showPanel(key: !auto)
        if auto, model.speech?.needsAnswer == true, let token = model.speech?.token, chimed.insert(token).inserted {
            env.chime()
        }
        env.hop(id)
        scheduleAutoHide()
    }

    /// Puts the bubble on screen at full opacity. Cancels a fade still running from a close a moment
    /// ago (the first click of a double-click): without that the fade could finish at alpha 0 and
    /// leave an invisible bubble that counts as open.
    private func showPanel(key: Bool) {
        fadeGen += 1
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    private func saveDraft() {
        guard let id = sessionID else { return }
        if model.draft.isEmpty && model.attachments.isEmpty { drafts[id] = nil }
        else { drafts[id] = (model.draft, model.attachments) }
    }

    /// Next cat that wants to talk, from the "+N more" chip. The current one waits its turn.
    private func showNext() {
        guard let cur = sessionID, let next = queue.first(where: { $0 != cur && env.catRect($0) != nil }) else { return }
        let stillWaiting = model.speech?.needsAnswer == true && model.status != .sent
        pendingClose?.cancel(); pendingClose = nil
        sessionID = nil
        open(next, auto: false)
        if stillWaiting { spoken[cur] = nil; queue.append(cur); updateWaiting() }
    }

    private func speech(for s: Session) -> Speech {
        let t = target(s)
        return Speech.make(s, hookPending: env.pendingApproval(s.id) != nil, canType: t.ok, appName: t.app)
    }

    /// Whether replies can be typed into this session's terminal (cached per process).
    private func target(_ s: Session) -> (ok: Bool, app: String?) {
        if let c = targets[s.id], c.pid == s.pid, c.tty == s.tty { return (c.ok, c.app) }
        var r: (ok: Bool, app: String?) = (TerminalJump.devicePath(s) != nil, nil)
        if let app = s.pid.flatMap(TerminalJump.owningApp(of:)) {
            r.app = app.localizedName
            if let id = app.bundleIdentifier { r.ok = r.ok && [TerminalJump.terminalID, TerminalJump.iTermID].contains(id) }
        }
        targets[s.id] = (s.pid, s.tty, r.ok, r.app)
        return r
    }

    /// Closes the bubble after `seconds`, unless `keep` is true then; in that case it re-checks every 3s
    /// so a bubble with a draft or a failure message closes once that's settled.
    private func scheduleClose(after seconds: TimeInterval, unless keep: @escaping () -> Bool = { false }) {
        pendingClose?.cancel()
        // `open` cancels pending closes, so this id can't close a newer bubble.
        let id = sessionID
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessionID == id else { return }
            if keep() { self.scheduleClose(after: 3, unless: keep); return }
            self.close(dismissed: false)
        }
        pendingClose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Status and "done" bubbles that the cat opened itself fade away; questions wait for you.
    private func scheduleAutoHide() {
        guard auto, let sp = model.speech, !sp.needsAnswer else { return }
        scheduleClose(after: 9) { [weak self] in
            guard let self else { return false }
            return !self.model.draft.isEmpty || !self.model.attachments.isEmpty || self.capturing
                || self.panel.isKeyWindow || self.model.status != .idle
        }
    }

    // MARK: live updates

    /// Called after every snapshot is applied to the tree and the room has been laid out.
    func update(entries list: [CatTreeView.Entry]) {
        entries = Dictionary(uniqueKeysWithValues: list.map { ($0.session.id, $0) })
        reviveIfHidden()
        targets = targets.filter { entries[$0.key] != nil }
        drafts = drafts.filter { entries[$0.key] != nil }
        refreshOpenBubble()
        for e in list { considerSpeaking(e.session) }
        speakNext()
        updateWaiting()
        outbox.prune(keeping: Set(entries.keys))
        outboxNote = outboxNote.filter { entries[$0.key] != nil }
        deliverQueued()
        syncQueue()
    }

    /// macOS can take the bubble off screen behind our back (a full-screen Space closing, a display
    /// change, sleep). The bubble then counts as open but can't be seen, and every later cat waits
    /// behind it. Put it back, unless we hid it on purpose (screenshot, typing into a terminal).
    func reviveIfHidden() {
        guard let id = sessionID, !panel.isVisible, !capturing, model.status != .sending else { return }
        guard env.catRect(id) != nil else { close(dismissed: false); return }
        StartupLog.write("Bubble was off screen while open; showing it again")
        placeNow()
        showPanel(key: false)
    }

    private func refreshOpenBubble() {
        guard let id = sessionID else { return }
        guard let e = entries[id], env.catRect(id) != nil else {
            StartupLog.write("Bubble closed for \(id.prefix(8)): \(entries[id] == nil ? "the cat left" : "the cat is off screen (room tucked or re-laid out)")")
            close(dismissed: false); return
        }
        guard let current = model.speech, model.status != .sending else { queuePlace(); return }
        let fresh = speech(for: e.session)
        if fresh.token != current.token {
            // The agent moved on. A new question or request always shows at once, even right
            // after you replied (it used to wait for this bubble to close and reopen).
            if fresh.needsAnswer {
                spoken[id] = fresh.token
                model.status = .idle
                model.speech = fresh
                model.generation += 1
                env.hop(id)
                scheduleAutoHide()
                syncQueue(); queuePlace(); return
            }
            // You opened this bubble: keep it up with what the cat is doing now, so you can keep
            // talking (anything typed while it works is queued).
            if !auto && (model.status == .sent || current.needsAnswer) {
                spoken[id] = fresh.token
                if model.status == .sent { model.status = .idle }
                showQuietly(fresh, over: current)
                syncQueue(); queuePlace(); return
            }
            // The cat spoke up on its own: after a reply that's success: let "Sent" show, then go.
            // An unanswered question that got answered in the terminal just closes.
            if model.status == .sent || (current.needsAnswer && !fresh.needsAnswer) {
                var frozen = current; frozen.token = fresh.token; frozen.choices = []; frozen.textReply = nil
                model.speech = frozen
                scheduleClose(after: model.status == .sent ? 0.9 : 0.2)
                return
            }
            spoken[id] = fresh.token
            if current.textReply == .queue, fresh.textReply == .queue {
                // Working ↔ thinking: the same bubble with fresher words. No pop, no hop, draft kept.
                showQuietly(fresh, over: current)
                syncQueue(); queuePlace(); return
            }
            model.status = .idle
            model.speech = fresh
            model.generation += 1
            env.hop(id)
            scheduleAutoHide()
        } else if fresh != current, model.status != .sent {
            // Same moment, better details (e.g. the reply text arrived after the Stop hook).
            showQuietly(fresh, over: current)
        }
        syncQueue()
        queuePlace()
    }

    /// Swaps in new words without replaying the pop. A finished typewriter shows the new text whole.
    private func showQuietly(_ fresh: Speech, over current: Speech) {
        let finished = model.anim.shown >= current.text.count
        model.speech = fresh
        if finished { model.anim.shown = fresh.text.count }
    }

    /// Cats speak up when they need you, finish, or get stuck.
    private func considerSpeaking(_ s: Session) {
        let urgent = s.wantsYou
        guard urgent || s.state == .done else { return }
        let token = Speech.token(s)
        guard spoken[s.id] != token, sessionID != s.id else { return }
        // No replaying old news from before launch; "done" is only worth saying while it's fresh.
        if s.stateSince < started.addingTimeInterval(-2) || (!urgent && Date().timeIntervalSince(s.stateSince) > 60) {
            spoken[s.id] = token; return
        }
        guard !queue.contains(s.id) else { return }
        if urgent {
            let firstCalm = queue.firstIndex { !(entries[$0]?.session.wantsYou ?? false) } ?? queue.endIndex
            queue.insert(s.id, at: firstCalm)
        } else {
            queue.append(s.id)
        }
    }

    private func speakNext() {
        queue.removeAll { id in
            guard let s = entries[id]?.session else { return true }
            // "Done" is only news for a minute. A question still waiting is still worth asking.
            if s.state == .done, !s.asksForReply, Date().timeIntervalSince(s.stateSince) > 60 { return true }
            return spoken[id] == Speech.token(s) || !(s.wantsYou || s.state == .done)
        }
        // A cat that's off screen (basket, room tucked) waits without blocking the others.
        guard let next = queue.first(where: { env.catRect($0) != nil }), let s = entries[next]?.session else { return }
        if isOpen {
            // A bubble that isn't asking anything and holds nothing you've typed gives way to a cat
            // that needs you, so a permission request never sits behind a status bubble.
            guard let cur = model.speech, !cur.needsAnswer, model.draft.isEmpty, model.attachments.isEmpty, !capturing,
                  model.status != .sending, s.wantsYou else { return }
            // A bubble you opened by clicking a cat stays yours: another cat finishing a job waits its
            // turn. Only something that needs an answer (a permission, a question) may cut in.
            guard auto || s.state == .permission || s.state == .question || s.asksForReply else { return }
            saveDraft()
        }
        open(next, auto: true)
    }

    private func updateWaiting() {
        let n = queue.filter { $0 != sessionID && (entries[$0]?.session.wantsYou ?? false) }.count
        if model.waiting != n { model.waiting = n }
    }

    /// The bubble melts away instead of blinking out. Reopening before it finishes cancels the fade.
    /// The words stay on the bubble while it fades, and are cleared once it is gone.
    private func fadeOut() {
        fadeGen += 1
        let gen = fadeGen
        let finish = { [weak self] in
            guard let self, self.fadeGen == gen else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
            self.model.speech = nil
            self.model.draft = ""
            self.model.attachments = []
            self.model.status = .idle
            self.model.anim.popped = false
        }
        guard panel.isVisible, !env.reduceMotion() else { finish(); return }
        panel.makeFirstResponder(nil)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: finish)
    }

    // MARK: placement

    private func queuePlace() {
        guard !placeQueued else { return }
        placeQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.placeQueued = false
            self?.placeNow()
        }
    }

    /// Keep the bubble beside its cat with the tail pointing at it. Above when there's room,
    /// otherwise below (the usual case, since the room hangs from the menu bar).
    private func placeNow() {
        guard let id = sessionID, let cat = env.catRect(id) else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(cat) }) ?? NSScreen.main else { return }
        host.layoutSubtreeIfNeeded()
        let height = host.fittingSize.height
        let width: CGFloat = 300
        let vf = screen.visibleFrame
        let above = cat.maxY + 4 + height <= vf.maxY
        if model.tailOnTop != !above { model.tailOnTop = !above }
        let x = min(max(cat.midX - width / 2, vf.minX + 8), vf.maxX - width - 8)
        let tailX = cat.midX - x
        if abs(model.tailX - tailX) > 0.5 { model.tailX = tailX }
        let y = above ? cat.maxY + 2 : cat.minY + 6 - height
        let frame = NSRect(x: x, y: max(vf.minY + 4, y), width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    // MARK: replies

    private func sendText(_ text: String) {
        guard let sp = model.speech else { return }
        let full = Attachments.reply(text: text, files: model.attachments)
        guard !full.isEmpty else { return }
        if sp.textReply == .queue {
            guard let id = sessionID else { return }
            guard outbox.add(full, to: id) != nil else {
                model.status = .failed("That's a lot queued already (\(MessageQueue.limit) max). Remove one first."); return
            }
            model.draft = ""
            model.attachments = []
            drafts[id] = nil
            outboxNote[id] = nil
            model.status = .queued
            env.hop(id)
            deliverQueued()   // it may have finished in the meantime
            syncQueue()
        } else if sp.textReply == .hookDeny {
            perform(.hook(allow: false), text: full)
        } else if let steps = sp.steps(forText: full) {
            perform(.keys(steps), text: full)
        }
    }

    // MARK: attachments

    private func attach(_ urls: [URL]) {
        guard isOpen else { return }
        for u in urls where !model.attachments.contains(u) { model.attachments.append(u) }
        // Keep the bubble (and its cursor) up while you're putting a reply together.
        pendingClose?.cancel(); pendingClose = nil
        panel.makeKeyAndOrderFront(nil)
    }

    private func chooseFiles() {
        let id = sessionID
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = true
        open.canChooseFiles = true
        open.prompt = "Attach"
        open.message = "Choose files to send to the agent"
        open.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        NSApp.activate(ignoringOtherApps: true)
        open.begin { [weak self] response in
            guard let self, response == .OK, self.sessionID == id else { return }
            self.attach(open.urls)
        }
    }

    /// macOS's own interactive capture: drag a region, or press Space to pick a window.
    /// The bubble steps aside so it isn't in the shot.
    private func takeScreenshot() {
        let id = sessionID
        let url = Attachments.newImageURL("Screenshot")
        panel.orderOut(nil)
        capturing = true
        pendingClose?.cancel(); pendingClose = nil
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", url.path]
        task.terminationHandler = { _ in
            DispatchQueue.main.async { [weak self] in
                // A moment's grace: the click that finished the capture is still being delivered.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.capturing = false }
                guard let self, self.sessionID == id else { return }
                self.panel.orderFrontRegardless()
                // Esc during capture leaves no file: nothing to attach.
                if FileManager.default.fileExists(atPath: url.path) { self.attach([url]) }
            }
        }
        do { try task.run() } catch { capturing = false; panel.orderFrontRegardless() }
    }

    private func perform(_ reply: Speech.Reply, text: String?) {
        guard let id = sessionID, let s = entries[id]?.session, let sp = model.speech, model.status != .sending else { return }
        if case .openTerminal = reply { openTerminal(); return }
        if case .open(let target) = reply { Opener.open(target); return }
        // Answer only the moment you were looking at. A waiting hook request is matched by the request
        // itself, so unrelated activity in the session can't make Allow fail.
        let hookStillWaiting: Bool = { if case .hook = reply { return sp.mood == .permission && env.pendingApproval(id) != nil }; return false }()
        guard hookStillWaiting || Speech.token(s) == sp.token else {
            model.status = .failed("The agent already moved on, so I didn't send that.")
            refreshOpenBubble(); return
        }
        model.status = .sending
        pendingClose?.cancel(); pendingClose = nil
        switch reply {
        case .hook(let allow):
            guard let request = env.pendingApproval(id) else {
                model.status = .failed("That request isn't waiting any more."); return
            }
            env.decide(request, allow ? .allow : .deny, text) { [weak self] accepted in
                guard let self, self.sessionID == id else { return }
                self.finishSend(accepted ? .sent : .failed("That request expired. Answer it in the terminal."), id: id)
            }
        case .keys(let steps):
            var hidden = false
            TerminalTyper.send(steps, to: s, stillValid: { [weak self] in
                // The live session must still be in the exact moment the bubble showed.
                guard let self, let live = self.entries[id]?.session else { return false }
                return Speech.token(live) == sp.token
            }, willFocusTerminal: { [weak self] in
                // Give up the keyboard so the keys can only reach the terminal.
                guard let self else { return }
                self.panel.makeFirstResponder(nil)
                self.panel.orderOut(nil)
                hidden = true
            }) { [weak self] outcome in
                guard let self, self.sessionID == id else { return }
                if hidden { self.panel.orderFrontRegardless() }
                switch outcome {
                case .sent: self.finishSend(.sent, id: id)
                case .needsAccessibility:
                    self.finishSend(.failed("Turn on Agent Cats in System Settings › Privacy & Security › Accessibility, then press send again."), id: id)
                case .failed(let why): self.finishSend(.failed(why), id: id)
                }
            }
        case .handoff:
            guard let request = env.pendingApproval(id) else { openTerminal(); return }
            env.decide(request, .handoff, nil) { [weak self] _ in self?.openTerminal() }
        case .openTerminal, .open:
            break
        }
    }

    private func finishSend(_ status: BubbleModel.Status, id: String) {
        model.status = status
        guard status == .sent else { refreshOpenBubble(); return }
        model.draft = ""
        model.attachments = []
        drafts[id] = nil
        env.hop(id)
        DispatchQueue.main.async { [weak self] in self?.deliverQueued() }
        // The agent usually reacts (token changes → close). If it doesn't visibly, tidy up anyway.
        scheduleClose(after: 4) { [weak self] in
            guard let self else { return false }
            return !self.model.draft.isEmpty || !self.model.attachments.isEmpty || self.panel.isKeyWindow
        }
        refreshOpenBubble()
    }

    // MARK: queued messages

    /// Pushes the open bubble's queue and the cat badges to the UI.
    private func syncQueue() {
        env.queued(outbox.counts)
        guard let id = sessionID else { return }
        let list = outbox.list(id)
        if model.queued != list { model.queued = list }
        let s = entries[id]?.session
        let note = list.isEmpty ? nil : outboxNote[id]
        if model.queueNote != note { model.queueNote = note }
        let header: String
        if s?.asksForReply == true || s?.state.needsAttention == true { header = "Queued · sends after you answer" }
        else if s.map(MessageQueue.canDeliver) == true { header = delivering ? "Queued · sending…" : "Queued · ready to send" }
        else { header = "Queued · sends when I finish" }
        if model.queueHeader != header { model.queueHeader = header }
        let canNow = !list.isEmpty && !delivering && s.map(MessageQueue.canDeliver) == true && outbox.next(for: s!) == nil
        if model.queueCanSendNow != canNow { model.queueCanSendNow = canNow }
    }

    /// Types the next queued message into a session whose turn just ended. One message per turn end,
    /// one session at a time; the reply it starts brings the next turn end, and the next message.
    private func deliverQueued() {
        guard !delivering else { return }
        if TerminalTyper.isBusy {
            // Your own reply is being typed: try again in a moment.
            guard !retryQueued else { return }
            retryQueued = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.retryQueued = false; self?.deliverQueued(); self?.syncQueue()
            }
            return
        }
        for (id, _) in outbox.counts.sorted(by: { $0.key < $1.key }) {
            guard let s = entries[id]?.session, let msg = outbox.next(for: s) else { continue }
            if sessionID == id, model.status == .sending { continue }
            outbox.markAttempt(s)
            guard target(s).ok else {
                outboxNote[id] = "I can't type into this terminal, so your message is waiting. Double-click me to send it yourself."
                continue
            }
            delivering = true
            let token = Speech.token(s)
            var hidden = false
            StartupLog.write("Delivering queued message to \(id.prefix(8))")
            TerminalTyper.send([.text(msg.text), .pause, .returnKey], to: s, stillValid: { [weak self] in
                // Checked against the turn end it's delivered at, not the busy moment it was queued in.
                guard let self, let live = self.entries[id]?.session else { return false }
                return Speech.token(live) == token && MessageQueue.canDeliver(live)
            }, willFocusTerminal: { [weak self] in
                // Keys must only reach the terminal, never a bubble you were typing in.
                guard let self, self.isOpen, self.panel.isVisible else { return }
                self.panel.makeFirstResponder(nil)
                self.panel.orderOut(nil)
                hidden = true
            }) { [weak self] outcome in
                guard let self else { return }
                self.delivering = false
                if hidden, self.isOpen { self.panel.orderFrontRegardless() }
                switch outcome {
                case .sent:
                    self.outbox.remove(msg.id, from: id)
                    self.outboxNote[id] = nil
                    self.env.hop(id)
                case .needsAccessibility:
                    self.outboxNote[id] = "Turn on Agent Cats in System Settings › Privacy & Security › Accessibility, then press Send now."
                case .failed(let why):
                    self.outboxNote[id] = why
                }
                self.syncQueue()
                self.deliverQueued()
            }
            syncQueue()
            return
        }
    }

    /// Counts of queued messages per session, for the connector's cat list.
    var queuedCounts: [String: Int] { outbox.counts }

    /// A message queued from outside the bubble (the Muse connector). Same queue, same delivery rules.
    func enqueueExternal(_ text: String, to id: String) -> String {
        guard entries[id] != nil else { return "That cat has left." }
        guard outbox.add(text, to: id) != nil else {
            return outbox.list(id).count >= MessageQueue.limit ? "That cat's queue is full (\(MessageQueue.limit))." : "Nothing to queue."
        }
        StartupLog.write("Queued a message from the connector for \(id.prefix(8))")
        syncQueue(); deliverQueued()
        return "Queued. It will be typed in when the cat finishes its turn."
    }

    func openTerminal() {
        guard let id = sessionID, let s = entries[id]?.session else { return }
        close()
        TerminalJump.open(s)
    }
}
