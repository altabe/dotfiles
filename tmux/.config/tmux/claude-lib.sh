# Shared helpers for rc-watchdog.sh and claude-keepalive.sh (sourced, not run).

# Claude Code runs as a binary named after its version, e.g. 2.1.294.
is_claude() { case $1 in claude | [0-9]*.[0-9]*.[0-9]*) return 0 ;; esac; return 1; }

# Idle = an input prompt is visible, its text is empty once dimmed ghost text
# is removed, and no "Thinking… (12s · …)" spinner line sits above it.
pane_idle() {
  local screen prompt
  screen=$(tmux capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  prompt=$(printf '%s\n' "$screen" | grep '❯' | tail -1)
  [ -n "$prompt" ] || return 1
  prompt=$(printf '%s' "$prompt" \
    | sed -E $'s/\e\\[2m[^\e]*//g; s/\e\\[[0-9;]*m//g; s/^.*❯//; s/[[:space:]\xc2\xa0]//g')
  [ -z "$prompt" ] || return 1
  ! printf '%s\n' "$screen" | sed -E $'s/\e\\[[0-9;]*m//g' | tail -15 \
    | grep -qE '… \(([0-9]+[hms] ?)+'
}

# A menu, picker, permission prompt or dialog is on screen.
menu_open() {
  tmux capture-pane -p -t "$1" 2>/dev/null | tail -25 \
    | grep -qE 'Esc to (close|cancel|go back|exit)|Enter to (select|confirm)|↑/↓ to (navigate|select)|Do you want to|Disconnect this session'
}

# A restart by rc-watchdog.sh is in progress for a session id: claude-keepalive.sh
# must not resume it in parallel. Markers older than 5 minutes are ignored.
RESTART_MARKS="$HOME/.local/state/claude-keepalive/restarting"
restart_in_progress() {
  local f="$RESTART_MARKS/$1"
  [ -f "$f" ] && [ $(( $(date +%s) - $(stat -f %m "$f") )) -lt 300 ]
}
