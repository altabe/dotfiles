---
name: read-sms
description: Read SMS/iMessage texts on this Mac (one-time login codes, bank/Clalit alerts, recent messages) from the local Messages database instead of asking the user to copy them.
---

Tomer wants you to read login codes yourself, never ask him to read or type them, and never send him off to log in himself.

## Quick way: the helper script

```sh
~/.claude/skills/read-sms/read-sms.sh [minutes=10] [limit=10]   # prints "localtime|sender|text", newest first
```

Run it with `dangerouslyDisableSandbox: true`: the sandbox blocks `~/Library/Messages`. The script queries `chat.db` directly, which works from every tmux session while the tmux server was started from kitty. Only when macOS refuses access does it fall back to a short-lived kitty (see below). Request the code, wait about 5 s, then run it. Codes such as Clalit's expire after 5 minutes, so type the code in straight away.

## The query (if you need a custom one)

`strftime()` returns TEXT, so CAST it to INTEGER, or the time filter silently returns nothing:

```sh
sqlite3 ~/Library/Messages/chat.db "SELECT datetime(m.date/1000000000+978307200,'unixepoch','localtime'), h.id, m.text FROM message m LEFT JOIN handle h ON m.handle_id=h.ROWID WHERE m.date/1000000000+978307200 > CAST(strftime('%s','now','-10 minutes') AS INTEGER) ORDER BY m.date DESC;"
```

If it comes back empty, check with `ORDER BY m.ROWID DESC LIMIT 5` before deciding the message didn't sync. An empty `text` means the body is stored in `attributedBody` instead.

## Obstacle: "authorization denied" on chat.db (macOS TCC)

Reading `chat.db` needs **Full Disk Access (FDA)**, and macOS checks it against the app that launched the process. Claude sessions run in tmux, so what counts is the app that started the **tmux server**:
- **Normal state (since 2026-12-06):** the tmux server was started from kitty, which has FDA, so every session reads `chat.db` directly. No kitty window opens.
- **When it breaks:** if the server was started some other way, sessions get `authorization denied` even with the sandbox off. The usual cause is the keepalive launchd job creating it at login before kitty opened tmux. Before 2026-12-06 the server had been started that way, on 2026-11-24. To check, run `ps -o command= -p $(tmux display -p '#{pid}')`. `tmux new-session -d ...` means keepalive started the server; plain `/opt/homebrew/bin/tmux` means it came from kitty. The parent pid is 1 either way, since the server daemonizes. Or just run `read-sms.sh` and watch for a kitty window opening.
- **Permanent fix: restart the tmux server from kitty** with the `tmux-restart` skill. It needs Tomer's approval, since every session goes down for about a minute.
- **Fallback without a restart:** `read-sms.sh` reruns the query in a **newly launched kitty** (`open -na kitty --args -o macos_quit_when_last_window_closed=yes script.sh`), which does have FDA, and reads the result back from a file. The option makes that kitty instance quit afterwards instead of lingering with no window.
- If even the fresh kitty fails, kitty itself lacks FDA. Ask Tomer to enable it under System Settings → Privacy & Security → Full Disk Access → kitty.

## Fallbacks tried on 2026-11-30, and what failed

- `osascript` to the Messages app returns `missing value` for chats and messages. That's useless.
- `screencapture` works once the terminal has **Screen Recording** permission (it was granted on 2026-11-30). Without it you get "could not create image from display". Use `open -a Messages`; plain AppleScript `activate` didn't bring it to the front. The window shows whichever chat was last open, though, and you can't scroll or search without Accessibility.
- System Events UI scripting (`keystroke`, reading UI elements) **needs Accessibility**, which isn't granted, so `entire contents` comes back with 0 elements and keystrokes are silently ignored.

Use the direct read (or its fresh-kitty fallback). The others are for when FDA is unavailable.
