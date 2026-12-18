import ApplicationServices
import AppKit
import ServiceManagement

/// Borderless, non-activating panel just under the menu bar, top right.
final class TreePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        // Shown on every Space, full-screen apps included. Set once, before the window is first
        // shown: macOS ignores a change to this while the window is already on screen.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false   // transparent window: take clicks everywhere, not just on drawn pixels
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Menu item that runs a closure (keeps per-cat menus free of selector plumbing).
final class CallbackItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = Monitor()
    private let dashboard = DashboardController()
    private var tour: TourController!
    private var statusItem: NSStatusItem!
    private var panel: TreePanel!
    private var tree: CatTreeView!
    private var timer: Timer?
    private var room: CatRoomView!
    private var visibility = WidgetVisibility()
    private var currentTreeSize = NSSize.zero
    private var outsideClickMonitor: Any?
    private var refreshQueued = false
    /// What the room last showed; a refresh that would draw the same thing is skipped.
    private var lastDrawn: [String] = []
    private var entries: [CatTreeView.Entry] = []
    private var bubble: BubbleController!
    private var control: ControlServer!
    private var museOn: Bool {
        get { UserDefaults.standard.object(forKey: "muse.on") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "muse.on") }
    }
    private var museMayAnswer: Bool {
        get { UserDefaults.standard.object(forKey: "muse.answer") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "muse.answer") }
    }
    private var shareRoot: URL? {
        get {
            if let p = UserDefaults.standard.string(forKey: "muse.root") { return URL(fileURLWithPath: p) }
            let guess = NSHomeDirectory() + "/Claude/Projects/AgentCats"
            return FileManager.default.fileExists(atPath: guess) ? URL(fileURLWithPath: guess) : nil
        }
        set { UserDefaults.standard.set(newValue?.path, forKey: "muse.root") }
    }
    private var roomShownExpanded = false
    private var collapsing = false
    private var presentGen = 0
    private lazy var chimeSound: NSSound? = {
        // A generic "meow" (Meow.ogg, CC0, opengameart.org/content/meow), loud enough to notice from another window.
        let s = Bundle.main.url(forResource: "meow", withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: true) }
            ?? NSSound(named: "Glass")
        s?.volume = 0.8
        return s
    }()

    private var preferredScale: Double {
        get { UserDefaults.standard.object(forKey: "scale") as? Double ?? 2.0 }
        set { UserDefaults.standard.set(newValue, forKey: "scale") }
    }
    /// Gone: a double-click on the rope or × hid everything, rope included. A cat that needs you
    /// still pops up (and goes again afterwards); the paw in the menu bar brings everything back.
    private var ropeHidden = false
    private var soundOn: Bool {
        get { UserDefaults.standard.object(forKey: "soundOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "soundOn") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        StartupLog.write("Application launch delegate entered")
        UserDefaults.standard.removeObject(forKey: "ropeHidden")   // was a sticky setting in 0.3.1
        // "Large" used to mean 1.5. Cats are bigger now: move that saved choice to the new default once.
        if !UserDefaults.standard.bool(forKey: "scale.v2") {
            UserDefaults.standard.set(true, forKey: "scale.v2")
            if UserDefaults.standard.object(forKey: "scale") as? Double == 1.5 { UserDefaults.standard.removeObject(forKey: "scale") }
        }
        guard let url = Bundle.main.url(forResource: "cats", withExtension: "json"), let book = SpriteBook(url: url) else {
            NSLog("AgentCats: missing cats.json"); NSApp.terminate(nil); return
        }
        panel = TreePanel()
        dashboard.model.book = book
        tour = TourController(book: book)
        CatStyle.shared.onChange = { [weak self] in self?.forceRefresh() }
        dashboard.model.onSetCat = { [weak self] session, cat in
            self?.monitor.roster.setCat(cat, for: session); self?.forceRefresh()
        }
        tree = CatTreeView(book: book)
        tree.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        bubble = BubbleController(env: .init(
            catRect: { [weak self] id in
                guard let self, self.visibility.isExpanded else { return nil }
                return self.tree.screenRect(for: id)
            },
            pendingApproval: { [weak self] id in self?.dashboard.model.approvals.first { $0.sessionID == id } },
            decide: { [weak self] request, decision, message, done in
                self?.resolveApproval(request.id, decision, message: message, done: done)
            },
            hop: { [weak self] id in self?.tree.hop(id) },
            reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
            chime: { [weak self] in self?.chime() },
            queued: { [weak self] counts in self?.tree.setQueued(counts) }))
        control = ControlServer(backend: museBackend())
        if museOn { control.start() }
        tree.onCatClick = { [weak self] s in self?.bubble.click(s) }
        tree.onCatDoubleClick = { [weak self] s in self?.bubble.doubleClick(s) }
        tree.onCatRightClick = { [weak self] s, e in self?.showCatMenu(s, e) }
        tree.onTreeClick = { [weak self] in self?.dashboard.show() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "Agent Cats")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(pawClicked)
        tree.onRightClick = { [weak self] e in self?.showMenu(e) }
        room = CatRoomView(tree: tree)
        room.rope.onPull = { [weak self] in self?.toggleRoom() }
        room.rope.onDoubleClick = { [weak self] in self?.vanish() }
        room.rope.reduceMotion = tree.reduceMotion
        room.onDashboard = { [weak self] in self?.showDashboard() }
        room.onHide = { [weak self] in self?.hideRoom() }
        room.onHideCompletely = { [weak self] in self?.vanish() }
        panel.contentView = room
        panel.alphaValue = 1
        if !CommandLine.arguments.contains("--background") { visibility.show() }
        presentRoom()
        StartupLog.write("Room ready at \(panel.frame); expanded=\(visibility.isExpanded)")
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(revealFromLaunch), name: Notification.Name("local.agentcats.reveal"), object: nil)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            // Clicking in another app dismisses the bubble first, then the room.
            if self.bubble.outsideClick() { return }
            guard self.visibility.isExpanded, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
            self.dismissRoom()
        }

        monitor.acceptsApprovals = true
        monitor.trace = { StartupLog.write($0) }
        dashboard.willShow = { [weak self] in
            guard let self else { return }
            self.dashboard.model.entries = self.entries
        }
        dashboard.model.onDecision = { [weak self] id, decision in
            self?.resolveApproval(id, decision, message: nil) { accepted in
                self?.dashboard.model.decisionMessage = accepted
                    ? (decision == .handoff ? "Continue in the agent’s window." : "Decision submitted to the waiting hook.")
                    : "This request is no longer waiting. Check the agent’s window."
            }
        }
        monitor.onChange = { [weak self] in self?.queueRefresh() }
        monitor.start(listen: true)
        StartupLog.write("Session monitor started")
        StartupLog.write("Accessibility (typing into Terminal): \(AXIsProcessTrusted() ? "granted" : "not granted")")
        // New install, or the app moved since the hooks were set up: walk through setup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.dashboard.showSetupIfNeeded() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.tour.shouldAutoShow == true { self?.tour.show() }
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tree.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self?.room.rope.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.forceRefresh() }
        // Switching Spaces (entering or leaving a full-screen app) can hide our windows: re-check.
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.forceRefresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.bubble.reviveIfHidden() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.forceRefresh()
        }
        // Time-based moments ("done" fading to idle, a request expiring) still get drawn even
        // when no new event arrives.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.queueRefresh() }
    }

    /// Redraw even if the sessions look unchanged (the screen or Space changed under us).
    private func forceRefresh() { lastDrawn = []; queueRefresh() }

    /// Answers a waiting hook approval; `done` runs on the main queue with whether it was still waiting.
    private func resolveApproval(_ id: String, _ decision: ApprovalProtocol.Decision, message: String?, done: @escaping (Bool) -> Void) {
        // A trail for "why did that get allowed?": every decision, and the input event behind it.
        let event = NSApp.currentEvent.map { "\($0.type.rawValue)@\($0.window?.className ?? "none")" } ?? "no event"
        StartupLog.write("Approval \(id.prefix(8)) -> \(decision) (event \(event))")
        dashboard.model.approvals.removeAll { $0.id == id }
        monitor.queue.async { [self] in
            let accepted = monitor.resolveApproval(id, decision: decision, message: message)
            DispatchQueue.main.async { done(accepted) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        revealFromLaunch()
        return true
    }

    @objc private func revealFromLaunch() {
        guard room != nil else { return }
        visibility.show()
        presentRoom()
        StartupLog.write("Room revealed by explicit open")
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        monitor.queue.sync { monitor.approvals.cancel() }
    }

    // MARK: refresh

    /// Coalesces bursts of events (a busy agent can emit dozens per second) into one redraw.
    private func queueRefresh() {
        DispatchQueue.main.async { [self] in
            guard !refreshQueued else { return }
            refreshQueued = true
            // Busy agents write many events a second; a few redraws a second are plenty.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
                refreshQueued = false
                monitor.queue.async { [self] in
                    let snap = monitor.snapshot()
                    let requests = monitor.approvals.requests.filter { $0.reply.pending }
                    let connectionMessage = monitor.listenerError
                    DispatchQueue.main.async {
                        if self.dashboard.model.approvals.map(\.id) != requests.map(\.id) { self.dashboard.model.approvals = requests }
                        if self.dashboard.model.connectionMessage != connectionMessage { self.dashboard.model.connectionMessage = connectionMessage }
                        self.apply(snap)
                    }
                }
            }
        }
    }

    private func apply(_ snap: [(session: Session, cat: String)]) {
        entries = snap.map { .init(session: $0.session, cat: $0.cat) }
        if dashboard.isVisible { dashboard.model.entries = entries }
        // Skip the redraw when nothing the room or bubble shows has changed (token counts and
        // cost tick constantly, but only the dashboard shows those).
        let drawn = snap.map { e -> String in
            let s = e.session
            return [s.id, e.cat, s.state.rawValue, "\(s.stateSince.timeIntervalSince1970)", s.activity ?? "", s.ask ?? "",
                    s.lastMessage ?? "", s.question?.text ?? "", "\(s.question?.options.count ?? 0)", s.cwd,
                    "\(s.pid ?? 0)", s.tty ?? "", "\(s.awaitingApproval)",
                    "\(s.tasks.last?.live.count ?? 0)|\(s.tasks.last?.live.last ?? "")|\(s.tasks.last?.files.count ?? 0)"].joined(separator: "\u{1}")
        } + dashboard.model.approvals.map(\.id) + ["\(preferredScale)", "\(NSScreen.screens.first?.visibleFrame.width ?? 0)"]
        if drawn == lastDrawn { return }
        lastDrawn = drawn
        guard let screen = NSScreen.screens.first else { return }   // the screen with the menu bar
        let vf = screen.visibleFrame
        let budget = Double(vf.width) * 0.45
        let layout = TreeLayout.compute(ordered: snap.map(\.session), maxWidth: budget, preferredScale: preferredScale)
        currentTreeSize = tree.update(entries: snap.map { .init(session: $0.session, cat: $0.cat) }, layout: layout)
        let attentionKeys = Set(snap.filter { $0.session.wantsYou }.map { Speech.token($0.session) }).union(dashboard.model.approvals.map { "approval|" + $0.id })
        visibility.update(attention: attentionKeys)
        let opening = presentRoom()
        if opening && !tree.reduceMotion {
            // Let the room finish dropping in before the cat starts talking.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in self?.bubble.update(entries: self?.entries ?? []) }
        } else {
            bubble.update(entries: entries)
        }
    }

    /// Shows the room in its current state. Returns true when the room is just now dropping down.
    @discardableResult
    private func presentRoom() -> Bool {
        guard room != nil else { return false }
        let expanded = visibility.isExpanded
        if !expanded, bubble?.isOpen == true { bubble.close(dismissed: false) }
        if !expanded && roomShownExpanded && !tree.reduceMotion && panel.isVisible {
            // Slide the room up first, then shrink the window to the cord (or vanish).
            roomShownExpanded = false
            collapsing = true
            timer?.invalidate(); timer = nil
            presentGen += 1
            let gen = presentGen
            room.animateOut { [weak self] in
                guard let self, self.presentGen == gen else { return }
                self.collapsing = false
                self.layoutRoom()
            }
            return false
        }
        if !expanded && collapsing { return false }   // the slide-up will finish the job
        presentGen += 1
        collapsing = false
        let opening = expanded && !roomShownExpanded
        roomShownExpanded = expanded
        layoutRoom()
        if opening && !tree.reduceMotion { room.animateIn() }
        return opening
    }

    /// Sizes and places the panel for the current state, with no animation of its own.
    private func layoutRoom() {
        guard let room, let screen = NSScreen.screens.first else { return }
        let expanded = visibility.isExpanded
        let size = room.update(expanded: expanded, treeSize: currentTreeSize,
                               count: entries.count,
                               attention: entries.filter { $0.session.wantsYou }.count)
        let vf = screen.visibleFrame
        // The rope remains anchored at the same horizontal position in both states.
        let frame = NSRect(x: vf.maxX - size.width - 14, y: vf.maxY - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        room.layoutSubtreeIfNeeded()
        if !expanded && ropeHidden {
            if panel.isVisible { panel.orderOut(nil) }
        } else if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = tree.reduceMotion ? 0 : 0.18
                panel.animator().alphaValue = 1
            }
        }
        if expanded {
            let fps: Double = tree.hasLivelyCats ? 6 : 2
            tree.tickInterval = 1 / fps
            startTimer(fps: fps)
        } else {
            timer?.invalidate(); timer = nil
        }
    }

    /// Rope click, × or menu: open the room, or tuck it back to the rope (which stays visible).
    @objc private func toggleRoom() {
        if visibility.isExpanded { hideRoom() } else { visibility.show(); presentRoom() }
    }
    private func hideRoom() { StartupLog.write("Room tucked (rope/×/menu)"); ropeHidden = false; visibility.hide(); presentRoom() }
    /// Clicking elsewhere: get out of the way, but stay gone if you had hidden everything.
    private func dismissRoom() {
        visibility.collapse()
        guard !visibility.isExpanded else { return }   // a cat still needs you: stay put
        StartupLog.write("Room tucked (click elsewhere)")
        presentRoom()
    }

    /// The paw always gets you back: it undoes "hide completely" and opens the room.
    @objc private func pawClicked() {
        if ropeHidden { ropeHidden = false; visibility.show(); presentRoom() } else { toggleRoom() }
    }

    /// Double-click on the rope: tuck away and disappear completely. Click the paw to bring it back.
    private func vanish() {
        ropeHidden = true
        visibility.hide()
        presentRoom()
    }

    @objc private func hideCompletely() { vanish() }

    @objc private func toggleSound() {
        soundOn.toggle()
        if soundOn { chime() }
    }

    private func chime() {
        guard soundOn, let s = chimeSound else { return }
        s.stop()
        s.play()
    }

    private func startTimer(fps: Double) {
        if let t = timer, abs(t.timeInterval - 1 / fps) < 0.001 { return }
        timer?.invalidate()
        let t = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in
            guard let self, self.panel.occlusionState.contains(.visible) else { return }   // no work when hidden
            self.tree.animate()
        }
        t.tolerance = 0.25 / fps
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: menu

    @objc private func showDashboard() {
        let needingAttention = entries.first { $0.session.wantsYou }?.session.id
        dashboard.show(session: needingAttention)
    }

    /// What the Muse connector can see and do. Runs on the connector's queue, so UI state is read on main.
    private func museBackend() -> ControlBackend {
        func onMain<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }
        return ControlBackend(
            cats: { [weak self] in onMain {
                guard let self else { return [] }
                let q = self.bubble.queuedCounts
                return self.entries.map { e in
                    ["name": e.cat, "agent": e.session.agent.rawValue, "project": e.session.project,
                     "state": e.session.state.displayLabel, "queued_messages": q[e.session.id] ?? 0,
                     "needs_you": e.session.wantsYou] as [String: Any]
                } } },
            requests: { [weak self] in onMain {
                guard let self else { return [] }
                return self.dashboard.model.approvals.map { a in
                    let cat = self.entries.first { $0.session.id == a.sessionID }?.cat ?? "?"
                    return ["request_id": a.id, "cat": cat, "wants_to": a.ask, "detail": a.detail] as [String: Any]
                } } },
            answer: { [weak self] id, allow, done in DispatchQueue.main.async {
                guard let self else { done("Agent Cats is closing."); return }
                guard self.dashboard.model.approvals.contains(where: { $0.id == id }) else { done("That request isn't waiting any more."); return }
                StartupLog.write("Muse answered request \(id.prefix(8)): \(allow ? "allow" : "deny")")
                self.resolveApproval(id, allow ? .allow : .deny, message: nil) { ok in done(ok ? (allow ? "Allowed." : "Denied.") : "It had already expired.") }
            } },
            queue: { [weak self] cat, text in onMain {
                guard let self, let e = self.entries.first(where: { $0.cat.caseInsensitiveCompare(cat) == .orderedSame }) else {
                    return "No cat named \(cat). Use list_cats to see the names."
                }
                return self.bubble.enqueueExternal(text, to: e.session.id)
            } },
            canAnswer: { [weak self] in self?.museMayAnswer ?? false },
            shareRoot: { [weak self] in self?.shareRoot })
    }

    @objc private func toggleAutoOpen() { Opener.autoOpenEnabled.toggle() }
    @objc private func toggleMuse() {
        museOn.toggle()
        if museOn { if !control.start() { museOn = false } } else { control.stop() }
    }
    @objc private func toggleMuseAnswer() { museMayAnswer.toggle() }
    @objc private func chooseShareRoot() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.prompt = "Share with Muse (read-only)"
        if let r = shareRoot { p.directoryURL = r }
        if p.runModal() == .OK { shareRoot = p.url }
    }
    @objc private func copyMuseLink() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(control.url, forType: .string)
    }

    private func showMenu(_ e: NSEvent) {
        let m = generalMenu(); ThemedMenu.theme(m)
        NSMenu.popUpContextMenu(m, with: e, for: tree)
    }

    private func generalMenu() -> NSMenu {
        let m = NSMenu()
        let title = NSMenuItem(title: "Agent Cats", action: nil, keyEquivalent: ""); title.isEnabled = false
        m.addItem(title)
        let toggle = NSMenuItem(title: visibility.isExpanded ? "Tuck away" : "Pull down cats", action: #selector(toggleRoom), keyEquivalent: "")
        toggle.target = self
        m.addItem(toggle)
        if !visibility.isExpanded || ropeHidden { toggle.action = #selector(pawClicked) }
        let open = NSMenuItem(title: "Open dashboard", action: #selector(showDashboard), keyEquivalent: "")
        open.target = self
        m.addItem(open)
        m.addItem(.separator())
        let gone = NSMenuItem(title: "Hide completely", action: #selector(hideCompletely), keyEquivalent: "")
        gone.target = self
        gone.toolTip = "Even the rope disappears. A cat that needs you still pops up. Click the paw to bring it back."
        m.addItem(gone)
        let autoOpen = NSMenuItem(title: "Cats open files for me", action: #selector(toggleAutoOpen), keyEquivalent: "")
        autoOpen.target = self; autoOpen.state = Opener.autoOpenEnabled ? .on : .off
        m.addItem(autoOpen)
        let sound = NSMenuItem(title: "Play a sound when a cat asks", action: #selector(toggleSound), keyEquivalent: "")
        sound.target = self; sound.state = soundOn ? .on : .off
        m.addItem(sound)
        let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self; login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        m.addItem(.separator())
        let muse = NSMenuItem(title: "Connect Muse", action: #selector(toggleMuse), keyEquivalent: "")
        muse.target = self; muse.state = museOn ? .on : .off
        m.addItem(muse)
        if museOn {
            let link = NSMenuItem(title: "Copy Muse connector link", action: #selector(copyMuseLink), keyEquivalent: "")
            link.target = self; m.addItem(link)
            let ans = NSMenuItem(title: "Let Muse answer requests", action: #selector(toggleMuseAnswer), keyEquivalent: "")
            ans.target = self; ans.state = museMayAnswer ? .on : .off; m.addItem(ans)
            let folder = NSMenuItem(title: "Shared folder: \(shareRoot?.lastPathComponent ?? "none")…", action: #selector(chooseShareRoot), keyEquivalent: "")
            folder.target = self; m.addItem(folder)
        }
        m.addItem(.separator())
        dashboard.model.refreshHookStatus()
        if dashboard.model.hooksReady == true {
            m.addItem(CallbackItem("Disconnect hooks…") { [weak self] in self?.confirmDisconnect() })
        } else {
            m.addItem(CallbackItem("Connect hooks…") { [weak self] in self?.dashboard.show(); self?.dashboard.model.previewHooks() })
        }
        m.addItem(CallbackItem("Take the tour") { [weak self] in self?.tour.show() })
        m.addItem(CallbackItem("About Agent Cats") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(options: [
                .credits: NSAttributedString(string: "Your coding agents, as cats. Approve requests, answer questions and see what they did — without leaving what you're doing.")])
        })
        m.addItem(.separator())
        for (name, v) in [("Big cats", 2.0), ("Medium cats", 1.5), ("Small cats", 1.0)] {
            let i = NSMenuItem(title: name, action: #selector(setScale(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = v; i.state = preferredScale == v ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        let q = NSMenuItem(title: "Quit Agent Cats", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(q)
        return m
    }

    private func showCatMenu(_ s: Session, _ e: NSEvent) {
        let m = NSMenu()
        let cat = entries.first { $0.session.id == s.id }?.cat ?? "Cat"
        let title = NSMenuItem(title: "\(cat) · \(s.project)", action: nil, keyEquivalent: ""); title.isEnabled = false
        m.addItem(title)
        m.addItem(CallbackItem(bubble.sessionID == s.id ? "Hide bubble" : "What do you need?") { [weak self] in self?.bubble.toggleNow(s) })
        m.addItem(CallbackItem("Open terminal") { TerminalJump.open(s) })
        if !s.cwd.isEmpty {
            m.addItem(CallbackItem("Open project folder") { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) })
        }
        m.addItem(CallbackItem("Show details…") { [weak self] in self?.dashboard.show(session: s.id) })
        if s.state != .gone {
            m.addItem(.separator())
            m.addItem(CallbackItem("End session…") { SessionEnder.confirmAndEnd(s, cat: cat) })
        }
        m.addItem(.separator())
        // Themed rows can't open submenus, so the general items follow inline.
        let general = generalMenu()
        for it in general.items { general.removeItem(it); m.addItem(it) }
        ThemedMenu.theme(m)
        NSMenu.popUpContextMenu(m, with: e, for: tree)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change “Open at login”"
            a.informativeText = "\(error.localizedDescription)\n\nMove Agent Cats to your Applications folder and try again, or add it in System Settings › General › Login Items."
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    private func confirmDisconnect() {
        let a = NSAlert()
        a.messageText = "Disconnect Agent Cats from your agents?"
        a.informativeText = "Removes the Agent Cats hooks from Claude Code and Codex settings (a backup is kept). Cats will only learn about sessions from their logs, and approvals go back to the terminal."
        a.addButton(withTitle: "Disconnect"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let done = NSAlert()
        done.messageText = dashboard.model.disconnectHooks()
        done.runModal()
    }

    @objc private func setScale(_ sender: NSMenuItem) {
        preferredScale = sender.representedObject as? Double ?? 2.0
        forceRefresh()
    }
}
