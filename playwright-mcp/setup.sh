#!/usr/bin/env bash
# One-command setup of the patched Playwright MCP (extension mode, real Chrome,
# no focus stealing, no leftover blank tabs) on this Mac. Safe to re-run.
#
#   ./setup.sh                  # asks for the token if none is configured yet
#   PLAYWRIGHT_MCP_EXTENSION_TOKEN=... ./setup.sh
#
# Needs: node + npm, the Claude Code CLI, and the "Playwright Extension"
# (Chrome Web Store id mmlmfjhmonkocbjadbfplnigmagldckm) in Chrome. Its token
# is shown on the extension's page; it is per Chrome install, so it is never
# stored in this repo, only in ~/.claude.json on this machine.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
NODE="$(command -v node)" || { echo "node not found"; exit 1; }
OUT_DIR="${PLAYWRIGHT_MCP_OUTPUT_DIR:-$HOME/.local/state/playwright-mcp-output}"
STATE_DIR="$HOME/.local/state/playwright-launcher"
LABEL=com.tomer.playwright-launcher
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

echo "== npm ci (pinned @playwright/mcp 0.0.86)"
cd "$HERE"
npm ci --no-audit --no-fund
# npm ci replaced node_modules, so the old pristine backup is stale
rm -f node_modules/playwright-core/lib/coreBundle.js.orig

echo "== patch playwright-core"
python3 "$HERE/patch-server.py"

echo "== token"
TOKEN="${PLAYWRIGHT_MCP_EXTENSION_TOKEN:-}"
if [ -z "$TOKEN" ]; then
  TOKEN="$(python3 -c 'import json,os
try: print(json.load(open(os.path.expanduser("~/.claude.json")))["mcpServers"]["playwright"]["env"]["PLAYWRIGHT_MCP_EXTENSION_TOKEN"])
except Exception: pass')"
fi
if [ -z "$TOKEN" ]; then
  read -r -s -p "Paste the Playwright Extension token (from the extension's page in Chrome): " TOKEN; echo
fi
[ -n "$TOKEN" ] || { echo "no token; aborting"; exit 1; }

echo "== Claude Code MCP server 'playwright' (user scope)"
mkdir -p "$OUT_DIR"
claude mcp remove --scope user playwright >/dev/null 2>&1 || true
claude mcp add --scope user playwright \
  -e PLAYWRIGHT_MCP_EXTENSION_TOKEN="$TOKEN" -e PLAYWRIGHT_MCP_BACKGROUND=true \
  -- "$NODE" "$HERE/node_modules/@playwright/mcp/cli.js" \
  --extension --output-dir "$OUT_DIR" --allow-unrestricted-file-access >/dev/null

echo "== launcher LaunchAgent"
mkdir -p "$STATE_DIR" "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$NODE</string>
    <string>$HERE/launcher.js</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>$STATE_DIR/launcher.stderr</string>
  <key>StandardOutPath</key><string>$STATE_DIR/launcher.stderr</string>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "== done. Restart Claude Code sessions so they load the patched server."
echo "   Launcher log: $STATE_DIR/launcher.log"
