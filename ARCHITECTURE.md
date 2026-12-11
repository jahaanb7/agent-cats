# Agent Cats architecture

Agent Cats is a macOS menu-bar app that shows each running Claude Code or Codex session as a pixel cat. A cat that needs something pops up a speech bubble where you can answer. It is plain Swift built with `swiftc`, with no dependencies and no network calls.

Generated from the GitNexus index (72 files, 3,204 symbols) plus `CLAUDE.md`. Process traces are from the graph. The glue between them is read from the code layout, not exhaustively verified.

## Functional areas

| Area | Folder | What it does |
|---|---|---|
| Shared | `Sources/Shared/` | Approval wire protocol and process/tty lookup. Compiled into every binary. |
| Core | `Sources/Core/` | UI-free engine. `Monitor` owns the sessions, approvals, cat roster and message queue. Also `HookInstaller`, `Speech`/`Summary` (plain-English text), `Control` (remote commands), `Parsers` (transcripts). |
| App | `Sources/App/` | The AppKit/SwiftUI app: `AppDelegate`, cat room and tree views, bubbles, `Dashboard`, tour, terminal jump and typing, `ControlServer`. Largest area (about 276 symbols). |
| CLI | `Sources/CLI/` | `agentcats` dev tool and `SelfTest.swift`. |
| Hook | `Sources/Hook/` | `agentcats-hook`, the small binary the agents run. |
| Tools | `Tools/Icon`, `Insta`, `Lockup`, `Reel` | Separate programs that render the icon, images and reel frames. |

## Diagram

```mermaid
flowchart LR
    subgraph Agents
        CC[Claude Code]
        CX[Codex]
    end
    Hook["agentcats-hook<br/>(Sources/Hook)"]
    CC -- command hook --> Hook
    CX -- command hook --> Hook
    Hook -- "JSON line, Unix socket<br/>(PermissionRequest stays open)" --> ES[EventServer]

    TR["Transcript tailing<br/>DirWatcher + Parsers"]
    PS["Process scan<br/>timer + DispatchSource"]
    CC -. writes .-> TR
    CX -. writes .-> TR

    subgraph Core["Core (UI-free engine)"]
        M[Monitor]
        SS[SessionStore]
        AS[ApprovalStore]
        MQ[MessageQueue]
        SP["Summary / Speech"]
        HI[HookInstaller]
        CT[Control]
        M --- SS
        M --- AS
        M --- MQ
        MQ --> SP
    end

    ES --> M
    TR --> M
    PS --> M

    subgraph App["App (AppKit + SwiftUI)"]
        AD[AppDelegate]
        Room["CatRoomView / CatTreeView"]
        Bub[BubbleController]
        Dash[Dashboard]
        CS[ControlServer]
        TT["TerminalTyper / TerminalJump"]
    end

    M -- observers on Monitor.queue --> AD
    AD --> Room
    AD --> Bub
    AD --> Dash
    Dash --> HI
    CS --> CT
    CT --> M
    Bub -- Allow / Deny / reply --> AS
    AS -- answer over open socket --> Hook
    Bub --> TT

    CLI["agentcats CLI + SelfTest"] --> Core
```

## Key execution flows

These come from the graph traces.

1. **Launch to first draw.** `applicationDidFinishLaunching` calls `forceRefresh`, `queueRefresh` and `apply` (all in `AppDelegate`). That reaches `CatTreeView.update`, which draws the sprites (`image`, `sisal`, `rect`) and ends in `CatRoomView.px`, the pixel-scaling helper. `setScale` follows the same path, so changing the cat size redraws everything the same way.
2. **Remote control.** `ControlServer.start` accepts a connection, receives a message and routes it. `Control.handle` in Core runs the call and sends back an `answer`. This is how the app can be driven from outside the UI.
3. **Dashboard.** `showDashboard` opens `DashboardView`, which calls `previewHooks`. That asks `HookInstaller.plan` what it would change in the agent settings, before anything is edited. The trace also reaches `MessageQueue.next` and `Speech.token`.
4. **Ask and answer (from `CLAUDE.md`, not a graph trace).** A Claude `PermissionRequest` reaches `EventServer` and the connection stays open. `Monitor` queues a message and the cat shows a bubble. The chime plays here, and it is now a meow (`Resources/meow.wav`). Your Allow or Deny goes back over the open socket. If the app is gone or the request expires, the hook exits quietly and the agent shows its own prompt.
5. **Reopen and toggles.** `applicationShouldHandleReopen`, `toggleRoom` and `showMenu` all end in the room view (`catRect`, `reduceMotion`), so they redraw the same way launch does.

## Things to know

- Accessibility permission is tied to the code signature, so `build.sh` pins the ad-hoc signing identifier. Don't change it.
- The graph only guessed names for some small clusters (`Cluster_68` and similar). They are not documented here.
- Search by keyword is off in the index (full-text extension unavailable). Use exact symbol names with `context` and `impact`.
