# agent-statusbar

Minimal macOS notch-flank & OLED-safe floating status widget for local coding agents (Claude, Codex, Gemini).

## Design

- **Built-in MacBook display (notch):** parks borderless, non-activating `NSPanel` windows inside `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea` — works with macOS menu bar hidden.
- **External display (OLED):** defaults to 0 pixels lit when idle; surfaces an ephemeral, low-luminance drifting pill when an agent is running or finished-unread, plus on-demand peek for quota windows.
- **Tracked per provider:**
  - Remaining 5-hour window % + reset countdown
  - Remaining weekly window % + reset countdown
  - Active run state + elapsed runtime + unread-after-completion badge (cleared when the owning app is focused)

## Build & Run

```bash
swift build
swift run AgentStatusBar
```
