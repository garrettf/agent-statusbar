# agent-statusbar

Minimal macOS floating status widget for Claude, Codex, and Gemini (Antigravity). Sits in the MacBook Pro notch flank when the menu bar is hidden, or top-right on external OLED displays.

<p align="center">
  <img src="docs/bar.png" alt="compact status bar" width="380" />
</p>

<p align="center">
  <img src="docs/popover.png" alt="compact matrix popover" width="420" />
</p>

## Behavior

- **Built-in display:** floats in `NSScreen.auxiliaryTopRightArea` without a menu bar. Drops below the menu bar (`mainMenu - 1`) when the cursor hits the top 2pt edge so auto-hide menu bars stay unobstructed.
- **External OLED:** anchored top-right, 65% opacity, drifts ±6pt every 2.5m. Visible while any agent is active, unacked, ≤ 20% quota, or within 5m of recent activity; hidden otherwise.
- **Status indicators:** dual bars (5h top, weekly bottom; amber ≤ 40%, red ≤ 20%), live runtime while running, pulsing icon + dot when finished while unfocused, clears on app focus.
- **Popover (click):** 5h/weekly quotas with reset timers, click a row to focus its app, configurable refresh interval (`30s`–`5m`). State persists across restarts in `~/Library/Application Support/agent-statusbar/state.json`.

## Data Sources

| Provider | Quotas | Live Status |
| :--- | :--- | :--- |
| Claude | `codexbar usage --json --provider claude` | HTTP hooks (`~/.claude/settings.json` → `127.0.0.1:47821/hook/claude`) |
| Codex | `codexbar usage --json --provider codex` | Command hooks (`~/.codex/hooks.json` → `127.0.0.1:47821/hook/codex`) |
| Gemini | `codexbar usage --json --provider antigravity` | Command hooks (`~/.gemini/config/hooks.json` → `127.0.0.1:47821/hook/antigravity`) |

## Install

Requires macOS 14+ and Swift 6.

1. **Install and authenticate CodexBar** (used only for its standalone CLI):
   ```bash
   brew install --cask codexbar
   ```
   Open `CodexBar.app` once to configure provider auth, then verify the CLI works:
   ```bash
   codexbar usage
   ```
   Once auth is confirmed, you can quit `CodexBar.app` permanently and disable launch-at-login — `agent-statusbar` calls the `codexbar` CLI directly.

2. **Build, install `AgentStatusBar.app`, and register lifecycle hooks:**
   ```bash
   ./scripts/install.sh
   ```
   (Or run from source with `swift run AgentStatusBar [--refresh-interval 90]`, and run `./scripts/install-hooks.sh` separately if needed.)

3. **Trust the Codex hooks** — Codex marks newly added command hooks as `untrusted` and won't execute them until approved. Open **Settings → Hooks** in Codex Desktop (or `/hooks` in the Codex CLI) and trust the 6 `~/.codex/hooks.json` entries.

## Hook Contents

`./scripts/install.sh` (via `./scripts/install-hooks.sh`) idempotently merges the entries below into your existing configs without overwriting other keys.

**Claude (`~/.claude/settings.json`):**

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

**Codex (`~/.codex/hooks.json`):**

> [!WARNING]
> Codex blocks new command hooks as `untrusted` by default. After running `./scripts/install.sh` (or `./scripts/install-hooks.sh`), approve all 6 entries in **Codex Desktop → Settings → Hooks** or via `/hooks` in the Codex CLI.

```json
{
  "hooks": {
    "UserPromptSubmit":  [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: UserPromptSubmit' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }],
    "PreToolUse":        [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: PreToolUse' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }],
    "PermissionRequest": [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: PermissionRequest' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }],
    "Stop":              [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: Stop' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }],
    "Interrupt":         [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: Interrupt' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }],
    "SessionEnd":        [{ "hooks": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: SessionEnd' --data-binary @- http://127.0.0.1:47821/hook/codex >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }] }]
  }
}
```

**Antigravity (`~/.gemini/config/hooks.json`):**

```json
{
  "agent-statusbar": {
    "PreInvocation": [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: PreInvocation' --data-binary @- http://127.0.0.1:47821/hook/antigravity >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }],
    "Stop":          [{ "type": "command", "command": "curl -s --max-time 1 -X POST -H 'Content-Type: application/json' -H 'X-Hook-Event: Stop' --data-binary @- http://127.0.0.1:47821/hook/antigravity >/dev/null 2>&1 || true; printf '{}'", "timeout": 3 }]
  }
}
```
