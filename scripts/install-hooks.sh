#!/usr/bin/env bash
set -euo pipefail

python3 - <<'PY'
import json
from pathlib import Path

CLAUDE_URL = "http://127.0.0.1:47821/hook/claude"
CODEX_URL = "http://127.0.0.1:47821/hook/codex"
ANTIGRAVITY_URL = "http://127.0.0.1:47821/hook/antigravity"

def load_json(path: Path) -> dict:
    if not path.exists():
        return {}
    text = path.read_text(encoding="utf-8").strip()
    return json.loads(text) if text else {}

def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")

# 1. Claude Code (~/.claude/settings.json)
claude_path = Path.home() / ".claude" / "settings.json"
claude_cfg = load_json(claude_path)
hooks = claude_cfg.setdefault("hooks", {})

claude_entry = {
    "matcher": "",
    "hooks": [{"type": "http", "url": CLAUDE_URL, "timeout": 2}],
}

claude_added = 0
for event in ("UserPromptSubmit", "PreToolUse", "Stop", "Notification", "SessionEnd"):
    groups = hooks.setdefault(event, [])
    already_present = any(
        any(h.get("url") == CLAUDE_URL for h in g.get("hooks", []))
        for g in groups
        if isinstance(g, dict)
    )
    if not already_present:
        groups.append(claude_entry)
        claude_added += 1

write_json(claude_path, claude_cfg)
print(f"✓ {claude_path} ({claude_added} hook(s) added, existing preserved)")

# 2. Antigravity / Gemini (~/.gemini/config/hooks.json)
agy_path = Path.home() / ".gemini" / "config" / "hooks.json"
agy_cfg = load_json(agy_path)

def agy_cmd(event: str) -> dict:
    return {
        "type": "command",
        "command": (
            f"curl -s --max-time 1 -X POST -H 'Content-Type: application/json' "
            f"-H 'X-Hook-Event: {event}' --data-binary @- {ANTIGRAVITY_URL} "
            f">/dev/null 2>&1 || true; printf '{{}}'"
        ),
        "timeout": 3,
    }

agy_cfg["agent-statusbar"] = {
    "PreInvocation": [agy_cmd("PreInvocation")],
    "Stop": [agy_cmd("Stop")],
}
write_json(agy_path, agy_cfg)
print(f"✓ {agy_path} (agent-statusbar hook block updated)")

# 3. Codex (~/.codex/hooks.json)
codex_path = Path.home() / ".codex" / "hooks.json"
codex_cfg = load_json(codex_path)
codex_hooks = codex_cfg.setdefault("hooks", {})

codex_added = 0
for event in ("UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop", "Interrupt", "SessionEnd"):
    groups = codex_hooks.setdefault(event, [])
    already_present = any(
        any(CODEX_URL in str(h.get("command", "")) for h in g.get("hooks", []))
        for g in groups
        if isinstance(g, dict)
    )
    if not already_present:
        groups.append({
            "hooks": [{
                "type": "command",
                "command": (
                    f"curl -s --max-time 1 -X POST -H 'Content-Type: application/json' "
                    f"-H 'X-Hook-Event: {event}' --data-binary @- {CODEX_URL} "
                    f">/dev/null 2>&1 || true; printf '{{}}'"
                ),
                "timeout": 3,
            }],
        })
        codex_added += 1

write_json(codex_path, codex_cfg)
print(f"✓ {codex_path} ({codex_added} hook(s) added, existing preserved)")
PY
