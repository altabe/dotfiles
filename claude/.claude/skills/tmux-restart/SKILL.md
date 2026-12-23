---
name: tmux-restart
description: Restart the tmux server from kitty while keeping every Claude Code session (resumed by ID in its restored pane). Use when sessions in tmux lack a macOS permission (Full Disk Access, Screen Recording, Accessibility, Automation…) that was granted to kitty or tmux after the server started, e.g. read-sms falls back to kitty or "authorization denied" on chat.db. Needs Tomer's approval every time.
---

# tmux-restart: restart tmux so it picks up new macOS permissions

## Why it's needed

macOS (TCC) checks a permission against the app that started the process. All Claude sessions run under the **tmux server**, so what counts is how the server was started:
- Started from kitty, it gets kitty's grants.
- Started by the keepalive launchd job (`tmux new-session -d ...` at login), it gets none of them.

A grant only reaches the sessions after the server is restarted from kitty. Check how it was started with `ps -o command= -p $(tmux display -p '#{pid}')`: plain `/opt/homebrew/bin/tmux` means kitty, `tmux new-session -d ...` means keepalive. The parent pid is 1 either way.

First done on 2026-12-06, for Full Disk Access (chat.db). Before that, the server dated from login on 2026-11-24.

## Rules

- **Tomer approves every restart.** It kills every tmux pane, so every Claude session is down for about a minute. Ask first, and name anything busy.
- rent-post (`3edd0006`) is normally exempt from tests and fixes. Ask about it explicitly; on 2026-12-06 Tomer said to include it.
- Never run the real thing from inside tmux by hand. The script detaches itself.

## Steps

1. **Dry run** (changes nothing): `~/.claude/skills/tmux-restart/tmux-restart.sh --dry-run` (unsandboxed).
   - It writes `~/.local/state/tmux-restart/map-<time>.json`, a mapping of every pane to its Claude session: ID, name, cwd, and whether it runs with `--dangerously-skip-permissions`.
   - It prints one line per session with `idle`/`BUSY`, and warns about cwds or names containing spaces (the resume command would break on them).
2. **Ask Tomer.** Show him the busy sessions, and rent-post.
3. **Run** `~/.claude/skills/tmux-restart/tmux-restart.sh` (unsandboxed). It re-launches itself detached and returns at once. This session dies with tmux a few seconds later.
4. **What it does** (log: `~/.local/state/tmux-restart/restart.log`):
   1. Builds a fresh map.
   2. Writes restart markers so claude-keepalive doesn't resume the sessions in parallel.
   3. Runs a resurrect save.
   4. Runs `tmux kill-server` and stops the old rc-watchdog.
   5. Runs `open -na kitty --args /opt/homebrew/bin/tmux`. Continuum restores the layout, and `.tmux.conf` starts a new rc-watchdog.
   6. Waits for every mapped pane, then types `cd <cwd> && claude --resume <id> -n <name> [--dangerously-skip-permissions]` into each one.
   7. After 60 s, removes the markers.
   8. Types a `[tmux-restart]` message into dotfiles:main once it's idle.
5. **On that message**, verify and report to Tomer:
   - Every session ID in the map has a live process in `~/.claude/sessions/*.json`, with a `bridgeSessionId` (Remote Control).
   - Exactly one `rc-watchdog.sh` is running.
   - The permission that prompted the restart now works (e.g. `read-sms.sh` reads directly, with no kitty window).

   Even without pane contents restored, a dead session's ID is in the map, and also on its old status line, which resurrect redraws.

## Known weak spot

After a reboot, keepalive may create the tmux server before Tomer opens kitty. The sessions then lack kitty's grants again, and the fix is another restart.
