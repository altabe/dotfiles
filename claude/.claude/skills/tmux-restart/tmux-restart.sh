#!/bin/bash
# Restart the tmux server from kitty, keeping every Claude session.
# Usage: tmux-restart.sh [--dry-run]
#   --dry-run  write the pane->session map, print it and the busy panes, change nothing.
# Without --dry-run it re-executes itself fully detached (double fork + setsid),
# because killing the tmux server kills whatever runs inside it.
STATE="$HOME/.local/state/tmux-restart"; mkdir -p "$STATE"
MAP="$STATE/map-$(date +%Y%m%dT%H%M%S).json"
LOG="$STATE/restart.log"
MARKS="$HOME/.local/state/claude-keepalive/restarting"
TMUX_BIN=/opt/homebrew/bin/tmux
. "$HOME/.config/tmux/claude-lib.sh"

build_map() {  # every tmux pane, with the live Claude session running in it (if any)
  python3 -I - "$1" <<'PY'
import glob,json,os,subprocess,sys
live={}
for f in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
    try: d=json.load(open(f)); os.kill(d["pid"],0)
    except Exception: continue
    t=d.get("tmux") or ""
    if "%" not in t: continue
    args=subprocess.run(["ps","-o","command=","-p",str(d["pid"])],capture_output=True,text=True).stdout.strip()
    live[t.rsplit(".",1)[-1]]=dict(pid=d["pid"],sid=d.get("sessionId"),name=d.get("name"),cwd=d.get("cwd"),
        skip="--dangerously-skip-permissions" in args,args=args)
out=subprocess.run(["tmux","list-panes","-a","-F","#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{window_name}\t#{pane_current_command}"],capture_output=True,text=True).stdout
rows=[]
for line in out.splitlines():
    p,addr,win,cmd=line.split("\t")
    rows.append(dict(pane=p,addr=addr,window=win,cmd=cmd,claude=live.get(p)))
json.dump(rows,open(sys.argv[1],"w"),indent=1)
bad=[r["addr"] for r in rows if r["claude"] and (not r["claude"]["cwd"] or " " in r["claude"]["cwd"] or " " in (r["claude"]["name"] or ""))]
if bad: print("WARNING: cwd/name with spaces or missing:",bad)
PY
}
sessions() {  # addr window sid cwd name skip|-
  python3 -I -c '
import json,sys
for r in json.load(open(sys.argv[1])):
    c=r["claude"]
    if c: print(r["addr"],r["window"],c["sid"],c["cwd"],c["name"] or r["window"],"skip" if c["skip"] else "-")' "$1"
}

if [ "$1" = --dry-run ]; then
  build_map "$MAP"
  sessions "$MAP" | while read -r addr win sid cwd name skip; do
    st=idle; pane_idle "=$addr" || st=BUSY
    echo "$addr $win ${sid:0:8} $name $skip $st"
  done
  echo "map: $MAP"; exit 0
fi

if [ -z "$TMUX_RESTART_DETACHED" ]; then
  TMUX_RESTART_DETACHED=1 nohup python3 -I -c '
import os,sys
if os.fork(): sys.exit(0)
os.setsid()
if os.fork(): sys.exit(0)
os.execv("/bin/bash",["bash",sys.argv[1]])' "$0" >/dev/null 2>&1 &
  echo "started detached; log: $LOG"; exit 0
fi

exec >>"$LOG" 2>&1
echo "=== $(date '+%F %T') start"
build_map "$MAP"; echo "map: $MAP"
IDS=$(sessions "$MAP" | awk '{print $3}')
mkdir -p "$MARKS"; rm -f "$MARKS/.tmux-restart-done"
touch_marks() { for id in $IDS; do touch "$MARKS/$id"; done; }   # keep claude-keepalive out
touch_marks; ( while [ ! -f "$MARKS/.tmux-restart-done" ]; do touch_marks; sleep 60; done ) &

"$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh" quiet && echo "resurrect saved: $(readlink "$HOME/.local/share/tmux/resurrect/last")"
OLD_WD=$(pgrep -f 'tmux/rc-watchdog.sh')
sleep 2
$TMUX_BIN kill-server; echo "kill-server: $?"
sleep 3
for p in $OLD_WD; do kill "$p" 2>/dev/null && echo "stopped old rc-watchdog $p"; done

# The new server is started by kitty, so it inherits kitty's TCC grants (Full Disk Access etc.).
open -na kitty --args $TMUX_BIN; echo "opened kitty with tmux"

ADDRS=$(sessions "$MAP" | awk '{print $1}')
for i in $(seq 90); do
  missing=0
  for a in $ADDRS; do $TMUX_BIN display-message -p -t "=$a" '#{pane_id}' >/dev/null 2>&1 || missing=$((missing+1)); done
  [ $missing = 0 ] && break; sleep 2
done
echo "restore wait: $missing pane(s) missing after $((i*2))s"
sleep 15   # let resurrect finish drawing pane contents and start shells

sessions "$MAP" | while read -r addr win sid cwd name skip; do
  if ! $TMUX_BIN display-message -p -t "=$addr" '#{pane_id}' >/dev/null 2>&1; then
    sess=${addr%%:*}
    $TMUX_BIN has-session -t "=$sess" 2>/dev/null || $TMUX_BIN new-session -d -s "$sess" -n "$win"
    $TMUX_BIN new-window -d -t "=$sess:" -n "$win"
    addr="$sess:$win"; echo "$sid: pane missing, made window $addr"
  fi
  cmd="cd '$cwd' && claude --resume $sid -n '$name'"
  [ "$skip" = skip ] && cmd="$cmd --dangerously-skip-permissions"
  $TMUX_BIN send-keys -t "=$addr" -l "$cmd"; sleep 0.3
  $TMUX_BIN send-keys -t "=$addr" Enter
  echo "resumed $sid in $addr ($win)"; sleep 2
done

sleep 60
touch "$MARKS/.tmux-restart-done"; for id in $IDS; do rm -f "$MARKS/$id"; done
pgrep -fl 'tmux/rc-watchdog.sh'
MAIN=$($TMUX_BIN display-message -p -t '=dotfiles:main' '#{pane_id}' 2>/dev/null)
for i in $(seq 30); do [ -n "$MAIN" ] && pane_idle "$MAIN" && break; sleep 10; done
$TMUX_BIN send-keys -t "$MAIN" -l "[tmux-restart] tmux server restarted and sessions resumed; log at $LOG, map at $MAP. Verify every Claude session in the map is running with Remote Control, re-test whatever permission prompted the restart, and report to Tomer."
sleep 0.5; $TMUX_BIN send-keys -t "$MAIN" Enter
echo "=== $(date '+%F %T') done"
