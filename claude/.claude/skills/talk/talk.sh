#!/bin/bash
# talk.sh on|off|status — point the shower-talk voice page at THIS Claude session (or nowhere).
# Run from the session itself (uses $TMUX_PANE). Never prints the access token.
set -uo pipefail
DIR=~/personal/delegates/shower-phone
LABEL=com.tomer.shower-receiver
PORT=8787
cmd=${1:-on}

ensure_receiver() {
  if ! curl -s -m 2 localhost:$PORT/ping >/dev/null; then
    launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/$LABEL.plist 2>/dev/null
    launchctl kickstart -k gui/$(id -u)/$LABEL 2>/dev/null; sleep 2
  fi
  curl -s -m 2 localhost:$PORT/ping >/dev/null || { echo "ERROR: receiver not answering on :$PORT (see $DIR/receiver.stdout.log)"; exit 1; }
}

session_name() {  # name of the Claude session running in pane $1
  python3 - "$1" <<'PY'
import glob, json, os, sys
pane = sys.argv[1]; best = None
for f in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
    try:
        d = json.load(open(f)); os.kill(int(d["pid"]), 0)
    except Exception:
        continue
    if str(d.get("tmux", "")).endswith("." + pane) and (best is None or d.get("updatedAt", 0) > best.get("updatedAt", 0)):
        best = d
print((best.get("name") or best["sessionId"][:8]) if best else "")
PY
}

phone_url() {
  local ts=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  command -v tailscale >/dev/null && ts=tailscale
  [ -x "$ts" ] || command -v tailscale >/dev/null || { echo ""; return; }
  "$ts" serve status 2>/dev/null | grep -o 'https://[^ ]*ts\.net[^ ]*' | head -1
}

case $cmd in
  on)
    [ -n "${TMUX_PANE:-}" ] || { echo "ERROR: not inside tmux; can't tell which session this is"; exit 1; }
    name=$(session_name "$TMUX_PANE")
    [ -n "$name" ] || { echo "ERROR: no Claude session registered for pane $TMUX_PANE"; exit 1; }
    ensure_receiver
    prev=$(sed -n 2p $DIR/target 2>/dev/null)
    printf '%s\n%s\n' "$TMUX_PANE" "$name" > $DIR/target
    echo "$(date '+%F %T') TARGET -> $TMUX_PANE ($name) via /talk" >> $DIR/receiver.log
    echo "OK: voice page now talks to this session: $name ($TMUX_PANE)${prev:+ (was: $prev)}"
    url=$(phone_url)
    if [ -n "$url" ]; then
      tok=$(~/personal/bin/secret get shower-token)
      printf '%s#t=%s' "${url%/}/" "$tok" | pbcopy
      echo "PHONE: page is at $url — full link with token copied to the Mac clipboard (Universal Clipboard → paste in iPhone Safari). Usually already on the Home Screen."
    else
      echo "PHONE: not set up yet (Tailscale + 'tailscale serve' missing; see $DIR/STATE.md Next steps)."
    fi
    ;;
  off)
    printf '\n\n' > $DIR/target
    echo "$(date '+%F %T') TARGET -> none via /talk off" >> $DIR/receiver.log
    echo "OK: voice page detached; speech will not be sent anywhere until /talk is run again."
    ;;
  status)
    echo "target: $(sed -n 1p $DIR/target 2>/dev/null) $(sed -n 2p $DIR/target 2>/dev/null)"
    curl -s -m 2 localhost:$PORT/ping >/dev/null && echo "receiver: up" || echo "receiver: DOWN"
    u=$(phone_url); echo "phone url: ${u:-not set up}"
    ;;
  *) echo "usage: talk.sh on|off|status"; exit 1;;
esac
