# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Agent Cats is a macOS 14+ (Apple Silicon) menu-bar app that shows each running Claude Code / Codex session as a pixel cat, and lets the user answer permission requests and questions from a speech bubble. It is plain Swift compiled with `swiftc` (no Xcode project, no SwiftPM, no external dependencies; only Command Line Tools are installed). Everything is local; there are no network calls.

## Commands

```sh
./build.sh                    # builds dist/AgentCats.app, dist/agentcats (CLI), dist/agentcats-hook
./install.sh                  # copies the verified build to ~/Applications and restarts a running copy
./dist/agentcats selftest     # core unit tests (Sources/CLI/SelfTest.swift)
./Tests/run-socket-tests.sh   # approval socket tests
./Tests/run-room-tests.sh     # room/cat UI tests (writes into dist/)
./package.sh                  # release zip dist/AgentCats-<version>.zip (version from Resources/Info.plist)
./Tools/make-reel.sh [original|news|pov|all]   # promo reels into dist/ (needs ffmpeg; Tools/setup-voice.sh once for Kokoro TTS)
```

- There is no single-test runner: each test is a standalone `main.swift` compiled together with an explicit list of source files. `Tests/run-bubble-preview.sh` and `Tests/run-dashboard-preview.sh` render previews of the bubble and dashboard.
- Handy dev CLI: `./dist/agentcats watch | sessions [--json] | layout | hooks plan|install --yes|uninstall --yes`.
- A new Swift file is picked up by `build.sh` automatically (it globs `Sources/<Target>/*.swift`), but the `Tests/run-*.sh` scripts list their source files by hand. If a test file starts using a new type, add the file to that script's `swiftc` line.
- Logs: `~/Library/Logs/AgentCats/startup.log` (launches and every Allow/Deny).

## Architecture

Three binaries are built from four source folders, all in a single module each (files are concatenated by `swiftc`, so there are no imports between them):

- `Sources/Shared/` is compiled into every binary: the approval wire protocol (`ApprovalProtocol.swift`) and process/tty lookup (`ProcInfo.swift`).
- `Sources/Core/` is the UI-free engine (used by the app and the CLI): `Monitor` ties together every input and owns `SessionStore`, `ApprovalStore`, the roster of cats and the message queue. All of its state lives on `Monitor.queue`, and observers are called on that queue.
- `Sources/App/` is the AppKit/SwiftUI app (`AgentCats`): the cat room, speech bubbles, dashboard, tour, terminal jump/typing. Depends on Core.
- `Sources/CLI/` (`agentcats`) holds the dev CLI and `SelfTest.swift`. `Sources/Hook/` (`agentcats-hook`) is the tiny binary the agents run.

Data flow: three sources feed `Monitor`:
1. **Hooks.** Claude/Codex run `agentcats-hook <claude|codex>` as a command hook. It tags the hook JSON with the agent's pid/tty (found by walking ancestors) and sends one JSON line over a Unix socket (`EventServer`, guarded by a `flock` lock file so a second instance can't steal the socket). Ordinary events are fire-and-forget. With `--approvals`, a Claude `PermissionRequest` keeps its connection open until the user decides in the app; if the app is gone or the request expires, the hook exits quietly and the agent falls back to its own prompt. Events that can't be delivered are spooled and drained at startup.
2. **Transcript tailing.** `DirWatcher` (FSEvents) watches `~/.claude/projects` and the Codex sessions dir; `Parsers.swift` turns Claude transcripts and Codex rollouts into events, so cats still work without hooks.
3. **Process scanning.** A timer finds agent processes and creates placeholder sessions, and tracks exit via `DispatchSourceProcess`.

`Summary.swift` and `Speech.swift` turn raw tool calls into the one-sentence plain-English text shown in bubbles (the raw command stays as small print). `HookInstaller.swift` edits the user's agent settings (backup first, keeps existing hooks) and must stay conservative. Replies are typed into the terminal by `TerminalTyper` (needs Accessibility on Terminal.app) and `TerminalJump` focuses the right window.

Art and branding: sprite data is in `Art/cats.json` (copied into the app bundle); `Tools/Icon`, `Tools/Insta`, `Tools/Lockup` and `Tools/Reel` are separate Swift programs that render the icon, Instagram images and reel frames. `marketing/CREATIVE_DIRECTOR.md` is the review playbook for reels.

## Gotchas

- Accessibility permission is keyed to the code signature's designated requirement. `build.sh` pins ad-hoc signing to `identifier "local.agentcats.app"` so rebuilds keep the grant. Don't change that, or users lose the permission on every update. Set `SIGN_IDENTITY` to use a real certificate.
- `build.sh` stages into a temp dir and only swaps in `dist/` on success, so a failed build leaves the previous app working. Keep that property in `build.sh` and `install.sh`.
- `dist/` is git-ignored. `docs/agent-cats-reel.mp4` and `docs/images/` are tracked and linked from the README.
