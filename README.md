# agent-statusbar

Minimal macOS floating status widget for **Claude**, **Codex**, and **Gemini** (Antigravity) — built for hidden menu bars, MacBook Pro notch flanks, and external OLED displays.

<p align="center">
  <img src="docs/bar.png" alt="agent-statusbar compact bar" width="460" />
</p>

<p align="center">
  <img src="docs/popover.png" alt="agent-statusbar Compact Matrix popover" width="440" />
</p>

## Features

- **Notch-flank native (no menu bar required):** parks a borderless, non-activating `NSPanel` inside `NSScreen.auxiliaryTopRightArea`. Dynamically yields below the menu bar (`mainMenu - 1`) the instant your cursor hits the top 2pt edge so revealing the macOS menu bar is never blocked.
- **External OLED hygiene:** anchors top-right, dims to 65% opacity, drifts inward ±6pt every 2.5m, stays visible while any agent is running, any response is unacked, any quota is ≤ 20%, or within a **5-minute grace window** after recent activity — then hides completely (0 pixels lit).
- **At-a-glance quotas + live status:**
  - Brand-colored vector marks + dual hairline bars (top = 5h window, bottom = weekly window; shifts to amber ≤ 40% and red ≤ 20%).
  - Live ticking runtime (`1:42`) when an agent is running; inline 5h % + reset countdown when idle.
  - Whole-icon pulse + sky-blue dot when a response finishes while you're in another app; clears automatically when you focus that app (or click the row in the popover).
  - Subagent-aware for Codex: Claude-invoked `codex_thread_bridge` subagents show active runtime without triggering an unread alert on completion.
- **Click-to-open Compact Matrix popover:** full 5h + weekly breakdown, click any row to focus its app (`Claude`, `ChatGPT/Codex`, `Gemini/Antigravity`, or owning terminal), cycle refresh interval (`30s` / `60s` / `90s` / `2m` / `5m`), manual refresh, and quit.
- **Restart-persistent:** atomically persists quotas, active session start times, and unacked state to `~/Library/Application Support/agent-statusbar/state.json`.

## How It Works

| Provider | Quotas (5h + Weekly) | Live Running / Unread Status |
| :--- | :--- | :--- |
| **Claude** | `codexbar usage --json --provider claude` | Native HTTP hooks (`~/.claude/settings.json` → `127.0.0.1:47821/hook/claude`) |
| **Codex** | `codexbar usage --json --provider codex` | Direct RFC 6455 WebSocket over `~/.codex/app-server-control/app-server-control.sock` |
| **Gemini** | `codexbar usage --json --provider antigravity` | Lifecycle hooks (`~/.gemini/config/hooks.json` → `127.0.0.1:47821/hook/antigravity`) |

Quotas are polled in parallel per provider via the standalone `codexbar` CLI (`CodexBar.app` does not need to be running).

## Requirements

- macOS 14+ (Sonoma or later) & Swift 6
- [CodexBar](https://github.com/steipete/CodexBar) CLI installed and authenticated:
  ```bash
  brew install --cask codexbar
  ```

## Build & Install

Build, bundle, ad-hoc sign, install into `/Applications/AgentStatusBar.app`, and relaunch:

```bash
./scripts/install.sh
```

Or run directly during development:

```bash
swift run AgentStatusBar
# Optional refresh interval override (seconds)
swift run AgentStatusBar --refresh-interval 45
```

## Hook Setup

### Claude Code (`~/.claude/settings.json`)

Add non-blocking HTTP hooks (`UserPromptSubmit`, `PreToolUse`, `Stop`, `Notification`, `SessionEnd`) pointing at `http://127.0.0.1:47821/hook/claude`:

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "matcher": "", "hooks": [{ "type": "http", "url": "http://127.0.0.1:47821/hook/claude", "timeout": 2 }] }],
    "PreToolUse":       [{ "matcher": "", "hooks": [{ "type": "http", "url": "http://127.0.0.1:47821/hook/claude", "timeout": 2 }] }],
    "Stop":             [{ "matcher": "", "hooks": [{ "type": "http", "url": "http://127.0.0.1:47821/hook/claude", "timeout": 2 }] }],
    "Notification":     [{ "matcher": "", "hooks": [{ "type": "http", "url": "http://127.0.0.1:47821/hook/claude", "timeout": 2 }] }],
    "SessionEnd":       [{ "matcher": "", "hooks": [{ "type": "http", "url": "http://127.0.0.1:47821/hook/claude", "timeout": 2 }] }]
  }
}
```

### Antigravity / Gemini (`~/.gemini/config/hooks.json`)

```json
{
  "agent-statusbar": {
    "PreInvocation": [
      {
        "type": "command",
        "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: PreInvocation' --data-binary @- http://127.0.0.1:47821/hook/antigravity >/dev/null 2>&1 || true; printf '{}'",
        "timeout": 3
      }
    ],
    "Stop": [
      {
        "type": "command",
        "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: Stop' --data-binary @- http://127.0.0.1:47821/hook/antigravity >/dev/null 2>&1 || true; printf '{}'",
        "timeout": 3
      }
    ]
  }
}
```

## Regenerating Screenshots

```bash
swift run AgentStatusBar --render-screenshots docs
```
