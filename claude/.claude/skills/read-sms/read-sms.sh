#!/bin/sh
# Print recent SMS/iMessages: "localtime|sender|text", newest first.
# Usage: read-sms.sh [minutes=10] [limit=10]
# Tries chat.db directly. That works when the tmux server was started from
# kitty (which has Full Disk Access). If macOS TCC denies it (e.g. the server
# was started by the keepalive launchd job at login), re-runs the query in a
# freshly launched kitty that quits when done, and reads the result back.
# Run the Bash call with dangerouslyDisableSandbox: true.
MIN=${1:-10}; LIM=${2:-10}
DB="$HOME/Library/Messages/chat.db"
SQL="SELECT datetime(m.date/1000000000+978307200,'unixepoch','localtime'), h.id, m.text FROM message m LEFT JOIN handle h ON m.handle_id=h.ROWID WHERE m.date/1000000000+978307200 > CAST(strftime('%s','now','-$MIN minutes') AS INTEGER) ORDER BY m.date DESC LIMIT $LIM;"

if out=$(sqlite3 "$DB" "$SQL" 2>&1); then printf '%s\n' "$out"; exit 0; fi
case "$out" in *"authorization denied"*|*"not permitted"*) ;; *) printf '%s\n' "$out" >&2; exit 1;; esac

TMP=$(mktemp -d "${TMPDIR:-/tmp}/readsms.XXXXXX")
cat > "$TMP/q.sh" <<EOF
#!/bin/sh
sqlite3 "$DB" "$SQL" > "$TMP/out.txt" 2>&1
touch "$TMP/done"
EOF
chmod +x "$TMP/q.sh"
open -na kitty --args -o macos_quit_when_last_window_closed=yes "$TMP/q.sh"
i=0; while [ ! -f "$TMP/done" ] && [ $i -lt 30 ]; do sleep 0.5; i=$((i+1)); done
if [ ! -f "$TMP/done" ]; then echo "fresh kitty did not finish; does kitty have Full Disk Access?" >&2; exit 1; fi
cat "$TMP/out.txt"; rm -rf "$TMP"
