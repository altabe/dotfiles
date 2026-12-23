#!/bin/bash
# Bring Remote Control back to Claude Code sessions in tmux by restarting them.
#
# Claude Code can only reconnect Remote Control at start-up (remoteControlAtStartup
# is on) or through /remote-control, whose status dialog left sessions stuck for
# hours (2026-12-01: "pa" sat ~7 h on it with messages queued). So instead of
# typing /remote-control, a session that lost its link is exited with /exit and
# resumed by ID (`claude --resume <id> -n <name> [--dangerously-skip-permissions]`)
# in the same tmux session and window name: in the pane if it dropped back to a
# shell, else in a new window (zsh -ic, as claude-keepalive.sh does).
#
# A session needs a restart when
#   - its ~/.claude/sessions/<pid>.json has had no bridgeSessionId for MISSING_GRACE s, or
#   - a new "Remote Control disconnected" line appeared on its screen (the bridge id
#     isn't always cleared on a disconnect),
# and it is not skipped because
#   - the newest disconnect says another connection took over, the session was
#     archived/ended from another device, or the login expired (a restart won't help);
#   - a background shell is running (it can't be recreated; rc-session.py guard),
#     or its argv has flags a resume can't repeat;
#   - it isn't idle: session status "idle", empty prompt, no spinner, no menu or
#     dialog, checked twice a few seconds apart;
#   - the network is down; or it is exempt (rent-post).
# Session cron jobs and an active /loop die with the process: after the resume
# the session is sent (delegate.py send) the exact list to recreate.
# Restarts back off per session: 1, 2, 5, 10, 30, then every 60 minutes.
#
# Also closes a /remote-control dialog left open on screen (seen on two passes).
# State: $STATE_DIR/sessions/<sessionId> = <pid> <disconnect lines seen> <link missing since>
#        <attempts> <last attempt> <hold until>
#
# Started by ~/.tmux.conf (run-shell -b); claude-keepalive.sh restarts it if gone.
# Usage: rc-watchdog.sh [--dry-run] [--once] [--only <pane_id>]   (--only: tests on one pane)

INTERVAL=30
BACKOFF=(60 120 300 600 1800 3600)
MISSING_GRACE=120
PROBE_URL=https://api.anthropic.com/
STATE_DIR="${TMPDIR:-/tmp}/rc-watchdog"
LOG="$STATE_DIR/log"
HERE="$HOME/.config/tmux"
INFO="$HERE/rc-session.py"
# Claude session IDs this script never touches (Tomer, 2026-11-24: rent-post
# must never risk getting stuck).
EXEMPT="3edd0006-d5d2-4e4e-8d67-72951242cd37"

. "$HERE/claude-lib.sh"

DRY_RUN=0
ONCE=0
ONLY=
while [ $# -gt 0 ]; do
  case $1 in
    --dry-run) DRY_RUN=1 ;;
    --once) ONCE=1 ;;
    --only) ONLY=$2; ONCE=1; shift ;;
  esac
  shift
done

mkdir -p "$STATE_DIR/sessions" "$RESTART_MARKS"

log() {
  if [ "$DRY_RUN" = 1 ]; then echo "  log: $*"; else printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; fi
}
# Logs a message for a session only when it differs from the last one logged for it.
log_once() {
  local f="$STATE_DIR/sessions/$1.msg"
  [ "$DRY_RUN" = 1 ] && { echo "  log: $2"; return; }
  local key=${2//[0-9]/}   # ignore changing numbers ("no link for 127s")
  [ "$(cat "$f" 2>/dev/null)" = "$key" ] && return
  printf '%s' "$key" > "$f"
  log "$2"
}

# One instance per machine; the tmux.conf run-shell fires on every reload.
LOCK="$STATE_DIR/lock"
if [ "$DRY_RUN" = 0 ] && [ "$ONCE" = 0 ]; then
  if ! mkdir "$LOCK" 2>/dev/null; then
    if kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null; then exit 0; fi
    rm -rf "$LOCK" && mkdir "$LOCK" || exit 0
  fi
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT
fi

# tmux send-keys that can't hang the loop: once (2026-12-02) a send-keys client
# blocked for minutes on a pane. Gives up after 10 s.
tsend() {
  tmux send-keys "$@" & local p=$! i
  for ((i = 0; i < 20; i++)); do kill -0 $p 2>/dev/null || { wait $p; return; }; sleep 0.5; done
  kill $p 2>/dev/null; log "send-keys $* timed out"; return 1
}

network_up() {
  # Any HTTP response means the server is reachable; 000 means it isn't.
  local code
  code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$PROBE_URL")
  [ "$code" != 000 ]
}

disconnect_lines() {
  tmux capture-pane -p -J -t "$1" -S -5000 2>/dev/null \
    | grep -E '^[[:space:]]*(⏺ )?Remote Control disconnected — '
}

# Restarting can't fix these; the newest disconnect line decides.
hopeless_reason() {
  local last
  last=$(disconnect_lines "$1" | tail -1)
  case $last in
    *"another connection took over"*) echo "another connection took over" ;;
    *"ended or archived from another device"* | *"no longer reports this session"*) echo "session archived/ended elsewhere" ;;
    *"login expired"*) echo "claude.ai login expired" ;;
  esac
}

# Session file status "idle" + prompt empty + no spinner + no menu or dialog.
fully_idle() {
  local pane=$1 pid=$2 st
  st=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' \
    "$HOME/.claude/sessions/$pid.json" 2>/dev/null)
  [ "$st" = idle ] && pane_idle "$pane" && ! menu_open "$pane"
}

# The Remote Control status dialog ("Disconnect this session … Esc to close").
rc_dialog_open() {
  tmux capture-pane -p -t "$1" 2>/dev/null | grep -q 'Disconnect this session'
}

# Waits up to $3 seconds for the dialog, pressing Escape whenever it shows,
# until it's gone. Returns 1 if it is still open at the end.
close_rc_dialog() {
  local pane=$1 label=$2 secs=$3 i seen=0
  for ((i = 0; i < secs; i++)); do
    if rc_dialog_open "$pane"; then
      seen=1
      tsend -t "$pane" Escape
      sleep 1
      rc_dialog_open "$pane" || { log "$label: closed Remote Control dialog"; return 0; }
    elif [ "$seen" = 1 ]; then
      return 0
    else
      sleep 1
    fi
  done
  rc_dialog_open "$pane" && { log "$label: Remote Control dialog still open after ${secs}s"; return 1; }
  return 0
}

# The /exit confirmation shown when background work would stop.
exit_dialog_open() {
  tmux capture-pane -p -t "$1" 2>/dev/null | grep -q 'Background work is running'
}
# Its list of what would stop, one item per line ("scheduled task · …").
exit_dialog_items() {
  tmux capture-pane -p -t "$1" 2>/dev/null \
    | sed -n '/will stop when you exit/,/1\. Exit and stop tasks/p' \
    | sed '1d;$d' | sed -E 's/^[[:space:]]+//' | grep -v '^$'
}

# pid of the live Claude process running session $1, if any.
live_pid() {
  python3 -I - "$1" <<'PY'
import glob, json, os, sys
for f in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
    try:
        d = json.load(open(f)); os.kill(d["pid"], 0)
    except Exception:
        continue
    if d.get("sessionId") == sys.argv[1]:
        print(d["pid"], (d.get("tmux") or "").rsplit(".", 1)[-1]); break
PY
}

# /exit the Claude in $pane and resume session $sid with $cmd. Returns 0 once a
# new process for $sid is running.
restart_session() {
  local pane=$1 label=$2 pid=$3 sid=$4 cmd=$5 tsess twin cwd i new q
  tsess=$(tmux display-message -p -t "$pane" '#{session_name}')
  twin=$(tmux display-message -p -t "$pane" '#{window_name}')
  cwd=$(tmux display-message -p -t "$pane" '#{pane_current_path}')
  [ -n "$tsess" ] && [ -n "$twin" ] && [ -n "$cwd" ] || { log "$label: can't read tmux session/window/cwd"; return 1; }

  touch "$RESTART_MARKS/$sid"
  log "$label: restarting $sid ($tsess:$twin, $cwd): /exit, then $cmd"
  tsend -t "$pane" -l '/exit'
  sleep 0.5
  tsend -t "$pane" Enter
  # With session crons, /exit asks first ("Background work is running … 1. Exit
  # and stop tasks / 2. Move to background and exit / 3. Stay"). Exit only if
  # everything listed is a scheduled task (recreated from the message after the
  # resume); anything else: Esc, so the session is never left on that dialog.
  local answered=0 items
  for ((i = 0; i < 30; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    if exit_dialog_open "$pane"; then
      if [ "$answered" = 1 ]; then sleep 1; continue; fi
      items=$(exit_dialog_items "$pane")
      if [ -n "$items" ] && ! printf '%s\n' "$items" | grep -qv '^scheduled task'; then
        if tmux capture-pane -p -t "$pane" | grep -qE '❯ *1\. Exit and stop tasks'; then
          log "$label: /exit asks about background work, all scheduled tasks ($(printf '%s\n' "$items" | grep -c .)): exit and stop tasks"
          tsend -t "$pane" Enter; answered=1
        else
          log "$label: /exit dialog not on 'Exit and stop tasks'; cancelling, leaving it alone"
          tsend -t "$pane" Escape; break
        fi
      else
        log "$label: /exit would stop more than scheduled tasks ($(printf '%s' "$items" | tr '\n' ';')); cancelling, leaving it alone"
        tsend -t "$pane" Escape; break
      fi
    fi
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    sleep 1
    exit_dialog_open "$pane" && { tsend -t "$pane" Escape; log "$label: closed the /exit dialog"; }
    log "$label: ERROR claude still running after /exit; leaving it alone"
    osascript -e "display notification \"$label: /exit didn't stop Claude; check the pane\" with title \"rc-watchdog\"" 2>/dev/null
    rm -f "$RESTART_MARKS/$sid"
    return 1
  fi
  sleep 1

  if [ -n "$(live_pid "$sid")" ]; then
    log "$label: $sid already running again (keepalive?), not starting another"
  elif tmux list-panes -a -F '#{pane_id}' | grep -qxF "$pane"; then
    # (display-message -t on a pane that's gone still succeeds, printing nothing)
    local pcmd
    pcmd=$(tmux display-message -p -t "$pane" '#{pane_current_command}')
    case $pcmd in
      zsh | bash | -zsh | -bash)
        log "$label: pane back at $pcmd, resuming there"
        tsend -t "$pane" -l "$cmd"
        tsend -t "$pane" Enter ;;
      *)
        log "$label: ERROR pane runs '$pcmd' after /exit, not a shell; not resuming"
        osascript -e "display notification \"$label: couldn't resume $sid\" with title \"rc-watchdog\"" 2>/dev/null
        rm -f "$RESTART_MARKS/$sid"
        return 1 ;;
    esac
  else
    q="'${cmd//\'/\'\\\'\'}'"
    if tmux has-session -t "=$tsess" 2>/dev/null; then
      log "$label: window closed, resuming in new window $tsess:$twin"
      tmux new-window -d -t "=$tsess:" -n "$twin" -c "$cwd" "zsh -ic $q"
    else
      log "$label: tmux session closed, recreating $tsess:$twin"
      tmux new-session -d -s "$tsess" -n "$twin" -c "$cwd" "zsh -ic $q"
    fi
  fi

  for ((i = 0; i < 90; i++)); do
    new=$(live_pid "$sid")
    [ -n "$new" ] && break
    sleep 1
  done
  rm -f "$RESTART_MARKS/$sid"
  if [ -z "$new" ]; then
    log "$label: ERROR $sid not running 90s after resume"
    osascript -e "display notification \"$label: resume of $sid didn't start\" with title \"rc-watchdog\"" 2>/dev/null
    return 1
  fi
  log "$label: $sid running again (pid/pane: $new)"
  return 0
}

# Sends the resumed session $2 the message $3 through delegate.py (which types it
# only when the session is ready, else queues it for keepalive's tick). Waits up
# to 90 s for the session to be idle first.
tell_recreate() {
  local label=$1 sid=$2 msg=$3 i p pane out
  for ((i = 0; i < 45; i++)); do
    read -r p pane <<< "$(live_pid "$sid")"
    [ -n "$pane" ] && fully_idle "$pane" "$p" && break
    sleep 2
  done
  out=$(python3 -I "$HOME/.claude/skills/delegate/delegate.py" send "$sid" --message "$msg" 2>&1)
  log "$label: asked $sid to recreate its schedules: $out"
}

check_pane() {
  local pane=$1 label=$2 info pid sid bridge status name key now count
  local kpid seen missing_since=0 attempts=0 last=0 hold=0 reason= why wait i cmd
  info=$(python3 -I "$INFO" pane "$pane")
  read -r pid sid bridge status name <<< "$info"
  [ -n "$sid" ] && [ "$sid" != - ] || return
  case " $EXEMPT " in *" $sid "*) return ;; esac
  key="$STATE_DIR/sessions/$sid"
  now=$(date +%s)
  count=$(disconnect_lines "$pane" | wc -l | tr -d ' ')
  if [ -f "$key" ]; then
    read -r kpid seen missing_since attempts last hold < "$key"
    # A new process (restarted, or by hand): lines already on screen are history.
    [ "$kpid" = "$pid" ] || { seen=$count; missing_since=0; }
  else
    seen=$count   # first look: lines already on screen are history, not news
  fi
  [ "$count" -lt "$seen" ] && seen=$count   # scrollback trimmed
  save() { [ "$DRY_RUN" = 1 ] || echo "$pid $seen ${missing_since:-0} ${attempts:-0} ${last:-0} ${hold:-0}" > "$key"; }

  if [ "$bridge" = none ]; then
    [ "$missing_since" -gt 0 ] || missing_since=$now
    [ $((now - missing_since)) -ge "$MISSING_GRACE" ] && reason="no Remote Control link for $((now - missing_since))s"
  else
    missing_since=0
  fi
  [ "$count" -gt "$seen" ] && reason="new disconnect message"

  if [ -z "$reason" ]; then
    if [ "$attempts" -gt 0 ]; then log "$label: Remote Control back"; attempts=0; fi
    rm -f "$STATE_DIR/sessions/$sid.msg"
    save; return
  fi

  why=$(hopeless_reason "$pane")
  if [ -n "$why" ]; then
    log_once "$sid" "$label: $reason, but $why; a restart won't help, leaving it"
    seen=$count; save; return
  fi
  [ "$now" -ge "${hold:-0}" ] || { save; return; }
  if [ "$attempts" -gt 0 ]; then
    i=$((attempts - 1)); [ $i -ge ${#BACKOFF[@]} ] && i=$((${#BACKOFF[@]} - 1))
    wait=${BACKOFF[$i]}
    [ $((now - last)) -ge "$wait" ] || { save; return; }
  fi

  network_up || { log_once "$sid" "$label: $reason, network down, waiting"; save; return; }
  fully_idle "$pane" "$pid" || { log_once "$sid" "$label: $reason, session busy, has input or a menu open, waiting"; save; return; }

  why=$(python3 -I "$INFO" guard "$pid")
  if [ -n "$why" ]; then
    log_once "$sid" "$label: $reason, NOT restarting: $why (rechecking in 10 min)"
    hold=$((now + 600)); save; return
  fi
  cmd=$(python3 -I "$INFO" cmd "$pid")
  case $cmd in
    UNSUPPORTED*)
      log_once "$sid" "$label: $reason, NOT restarting: ${cmd#UNSUPPORTED: } can't be repeated on resume (rechecking in 1 h)"
      hold=$((now + 3600)); save; return ;;
  esac

  if [ "$DRY_RUN" = 1 ]; then
    echo "  would restart $label ($name, $sid): $reason; then: $cmd"
    return
  fi
  # Second look a few seconds later, right before acting.
  sleep 3
  fully_idle "$pane" "$pid" || { log_once "$sid" "$label: $reason, became busy, waiting"; save; return; }

  attempts=$((attempts + 1)); last=$now
  log "$label: $reason, restart attempt $attempts"
  # Whatever the outcome, the next pass sees a different pid and re-baselines
  # the disconnect lines already on screen.
  # Crons / a /loop this process made die with it: tell the resumed session to
  # recreate them (Tomer, 2026-12-02), listing them exactly from the transcript.
  local msg
  msg=$(python3 -I "$INFO" message "$pid")
  if restart_session "$pane" "$label" "$pid" "$sid" "$cmd"; then
    pid=restarted
    [ -n "$msg" ] && tell_recreate "$label" "$sid" "$msg"
  fi
  save
}

while :; do
  tmux list-panes -a -F '#{pane_id} #{session_name}:#{window_index}.#{pane_index} #{pane_current_command}' 2>/dev/null \
    | while read -r pane label cmd; do
        is_claude "$cmd" || continue
        [ -z "$ONLY" ] || [ "$pane" = "$ONLY" ] || continue
        [ "$DRY_RUN" = 1 ] && echo "$label ($pane): $(python3 -I "$INFO" pane "$pane") disconnects=$(disconnect_lines "$pane" | wc -l | tr -d ' ') idle=$(pane_idle "$pane" && echo yes || echo no) menu=$(menu_open "$pane" && echo open || echo no)"
        # Safety net: a Remote Control dialog left open by anything (an earlier
        # version of this script, a stray keypress) blocks the session and its
        # queued messages. Seen on two passes in a row (≥30 s apart) = left
        # open, not just opened by Tomer on screen this moment. Never in rent-post.
        sid=$(python3 -I "$INFO" pane "$pane" | cut -d' ' -f2)
        case " $EXEMPT " in *" $sid "*) continue ;; esac
        dkey="$STATE_DIR/${pane#%}.dialog"
        if rc_dialog_open "$pane"; then
          if [ "$DRY_RUN" = 1 ]; then
            echo "  dialog open: would close it if still open next pass"
          elif [ -f "$dkey" ]; then
            log "$label: Remote Control dialog left open, closing it"
            close_rc_dialog "$pane" "$label" 5
            rm -f "$dkey"
          else
            touch "$dkey"
          fi
          continue
        fi
        rm -f "$dkey"
        check_pane "$pane" "$label"
      done
  [ "$ONCE" = 1 ] && break
  tmux list-sessions >/dev/null 2>&1 || exit 0
  sleep "$INTERVAL"
done
