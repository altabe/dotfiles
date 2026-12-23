---
name: talk
description: Hands-free voice conversation with THIS session from Tomer's phone (e.g. in the shower). Points the shower-talk voice page at the current session so his speech arrives here as "Transcription:" messages, and switches this session into voice-reply style. Use when Tomer runs /talk (or "/talk off" to stop), or asks to talk to this session by voice.
---

## Start (default)
Run `~/.claude/skills/talk/talk.sh on` (unsandboxed; it uses this session's own tmux pane). Report its result in one line. If it says PHONE is not set up, say so in one line and point to `~/personal/delegates/shower-phone/STATE.md`; don't start the setup unless Tomer asks.

Never print the access token. The script copies the full phone link to the clipboard itself.

## Stop
`/talk off` → run `~/.claude/skills/talk/talk.sh off`. `/talk status` → `talk.sh status`.

## While voice mode is on
Messages that start with `Transcription:` are Tomer speaking, transcribed locally by whisper. He reads your replies on his phone from about a meter away, with wet hands.
- **Fix transcription errors from context** silently. If a key word is ambiguous and it matters (a name, a number, a destructive action), ask instead of guessing. The audio file is the newest in `~/personal/delegates/shower-phone/segments/`; re-run `~/personal/bin/transcribe` on it with `-l he` or `-l en` if the language looks wrong.
- **Several Transcription messages in a row** may be one thought split at a pause. Read them together before acting.
- **Replies: short, answer first.** No wide tables, no long code blocks, and keep file paths short. Plain lists are fine.
- **Before any outward or irreversible action** (sending messages, payments, deleting), restate exactly what you'll do and wait for a spoken yes. A misheard word must never trigger it.
- Voice mode stays on until `/talk off`, or until another session runs `/talk`, which takes the page over.
