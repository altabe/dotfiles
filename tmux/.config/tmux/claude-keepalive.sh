#!/bin/bash
# Keep long-lived Claude Code sessions running in tmux, with Remote Control on.
#
# Run by launchd at login and every 10 minutes
# (~/Library/LaunchAgents/com.personal.claude-keepalive.plist). For each kept
# session it makes sure Claude is running, resuming the conversation by ID in
# its tmux session and window if not. Lost Remote Control inside a running
# session is left to rc-watchdog.sh (started from .tmux.conf), which restarts
# the session with --resume; while it does, a marker in
# ~/.local/state/claude-keepalive/restarting/ tells this script to keep out.
# Shared helpers (is_claude, pane_idle, the marker) live in claude-lib.sh.
#
# A session whose Claude process is alive counts as running wherever its window
# is, so windows can be moved between tmux sessions without being duplicated.
#
# Kept sessions come from two places:
#   ~/.local/state/claude-keepalive/sessions  lines: <tmux-session> <window> <cwd> <session-uuid>
#   ~/personal/delegates.csv                  in-progress/waiting/blocked delegates, kept in
#                                             d-<delegating session>:<name> (delegate.py keepalive-targets)
#
# Afterwards it runs `delegate.py tick`: queued messages to delegates, pending
# closes and the weekly sweep.
#
# Usage: claude-keepalive.sh [--dry-run]

MANIFEST="$HOME/.local/state/claude-keepalive/sessions"
DELEGATE_PY="$HOME/.claude/skills/delegate/delegate.py"
LOG="$HOME/Library/Logs/claude-keepalive.log"
SESSIONS_DIR="$HOME/.claude/sessions"

DRY_RUN=0
[ "$1" = --dry-run ] && DRY_RUN=1

mkdir -p "$(dirname "$LOG")"
log() {
  if [ "$DRY_RUN" = 1 ]; then echo "$*"; else printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; fi
}
run() { [ "$DRY_RUN" = 1 ] || "$@"; }

# zsh -i loads .zshrc, so claude gets the usual PATH and alias (auto mode).
# $3: extra flags (delegates: --dangerously-skip-permissions unless started with --no-skip).
claude_cmd() { printf "zsh -ic 'claude --resume %s -n %s%s'" "$1" "$2" "${3:+ $3}"; }

targets() {
  [ -f "$MANIFEST" ] && grep -v '^\s*#' "$MANIFEST" | grep -v '^\s*$'
  [ -f "$DELEGATE_PY" ] && python3 -I "$DELEGATE_PY" keepalive-targets
}

. "$HOME/.config/tmux/claude-lib.sh"   # is_claude, pane_idle, restart_in_progress

# For the live Claude process of a session id, prints "<bridge> <pane>":
# its Remote Control session (bridgeSessionId, or "none") and its tmux pane
# (%N, or "-"), from ~/.claude/sessions/<pid>.json. Prints nothing if no
# process is running that session.
live_info() {
  python3 -I - "$SESSIONS_DIR" "$1" <<'PY'
import glob, json, os, sys
for f in glob.glob(os.path.join(sys.argv[1], "*.json")):
    try:
        d = json.load(open(f))
        os.kill(d["pid"], 0)
    except Exception:
        continue
    if d.get("sessionId") == sys.argv[2]:
        t = d.get("tmux") or ""
        print(d.get("bridgeSessionId") or "none", t.rsplit(".", 1)[-1] if "%" in t else "-")
        break
PY
}

# Claude is running in <pane>; turn Remote Control on if it has none.
ensure_rc() {
  local target=$1 bridge=$2 pane=$3
  [ "$bridge" = none ] || return
  # Disabled 2026-11-24: typing /remote-control left sessions stuck on its dialog.
  # Remote Control starts on its own (remoteControlAtStartup); only log it now.
  log "$target: no Remote Control session (not sending /remote-control)"
  return
  if pane_idle "$pane"; then
    log "$target: no Remote Control session, sending /remote-control"
    run tmux send-keys -t "$pane" -l '/remote-control'
    sleep 0.5
    run tmux send-keys -t "$pane" Enter
    # Close the status dialog it opens so the input box is usable again.
    sleep 5
    run tmux send-keys -t "$pane" Escape
  else
    log "$target: no Remote Control session, pane busy, retrying next run"
  fi
}

ensure() {
  local sess=$1 win=$2 cwd=${3/#\~/$HOME} id=$4 flags=$5 target="$1:$2" cmd info bridge pane
  cmd=$(claude_cmd "$id" "$win" "$flags")

  if restart_in_progress "$id"; then
    log "$target: rc-watchdog is restarting $id, leaving it"
    return
  fi
  info=$(live_info "$id")
  if [ -n "$info" ]; then
    read -r bridge pane <<< "$info"
    [ "$pane" = - ] && pane="=$sess:$win"
    ensure_rc "$target" "$bridge" "$pane"
    return
  fi

  if ! tmux has-session -t "=$sess" 2>/dev/null; then
    log "$target: tmux session missing, creating it and resuming $id"
    run tmux new-session -d -s "$sess" -n "$win" -c "$cwd" "$cmd"
    return
  fi
  if ! tmux list-windows -t "=$sess" -F '#{window_name}' | grep -qxF "$win"; then
    log "$target: window missing, resuming $id"
    run tmux new-window -d -t "=$sess:" -n "$win" -c "$cwd" "$cmd"
    return
  fi

  # The window exists. If Claude exited back to a shell, start it again there.
  if ! is_claude "$(tmux display-message -p -t "=$sess:$win" '#{pane_current_command}')"; then
    log "$target: claude not running in pane, resuming $id"
    run tmux send-keys -t "=$sess:$win" -l "claude --resume $id -n $win${flags:+ $flags}"
    run tmux send-keys -t "=$sess:$win" Enter
    return
  fi
  log "$target: claude running in window but session $id not found in $SESSIONS_DIR"
}

targets | while read -r sess win cwd id flags; do
  [ -n "$id" ] && ensure "$sess" "$win" "$cwd" "$id" "$flags"
done

# Queued messages to delegates, pending closes and the weekly sweep.
if [ -f "$DELEGATE_PY" ]; then
  if [ "$DRY_RUN" = 1 ]; then
    echo "would run: delegate.py tick"
  else
    python3 -I "$DELEGATE_PY" tick 2>&1 | while read -r line; do log "delegate: $line"; done
  fi
fi

# Claude login expiry warning (Tomer, 2026-12-01: an expired login must never
# happen again). The login lasts ~30 days and can't be renewed unattended (the
# authorize page shows a CAPTCHA), so from LOGIN_WARN_DAYS before expiry, once a
# day, show a macOS notification and ask the main session to alert Tomer.
LOGIN_WARN_DAYS=5
: "${USER:=$(id -un)}"; export USER LOGNAME="${LOGNAME:-$USER}"  # claude reads the keychain login only with these set
LOGIN_STAMP="$HOME/.local/state/claude-keepalive/login-warned"
login_days=$(claude auth status 2>/dev/null | python3 -I -c '
import json, sys, datetime
e = json.load(sys.stdin).get("loginExpiresAt")
if e:
    t = datetime.datetime.fromisoformat(e.replace("Z", "+00:00"))
    print(int((t - datetime.datetime.now(datetime.timezone.utc)).total_seconds() // 86400))
' 2>/dev/null)
if [ -n "$login_days" ] && [ "$login_days" -le "$LOGIN_WARN_DAYS" ] && [ "$(cat "$LOGIN_STAMP" 2>/dev/null)" != "$(date +%F)" ]; then
  msg="Claude Code login expires in $login_days day(s). Run /login in any session on the Mac (one click in Chrome) before it does, or every session stops."
  main_pane=$(tmux display-message -p -t '=dotfiles:main' '#{pane_id}' 2>/dev/null)
  if [ "$DRY_RUN" = 1 ]; then
    echo "would warn: $msg"
  elif [ -n "$main_pane" ] && pane_idle "$main_pane"; then
    osascript -e "display notification \"$msg\" with title \"Claude login\" sound name \"Glass\"" 2>/dev/null
    tmux send-keys -t "$main_pane" -l "[keepalive] $msg Alert Tomer on his phone (push notification) and in chat."
    sleep 0.5
    tmux send-keys -t "$main_pane" Enter
    date +%F > "$LOGIN_STAMP"
    log "login expires in $login_days day(s): warned"
  else
    log "login expires in $login_days day(s): main busy, warning next run"
  fi
fi

# rc-watchdog.sh normally starts with the tmux server; start it if it's gone.
if tmux list-sessions >/dev/null 2>&1 && ! pgrep -f 'tmux/rc-watchdog.sh' >/dev/null; then
  log "rc-watchdog not running, starting it"
  run tmux run-shell -b "$HOME/.config/tmux/rc-watchdog.sh"
fi
