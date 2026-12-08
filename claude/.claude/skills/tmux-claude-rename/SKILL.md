---
name: tmux-claude-rename
description: Rename the current Claude Code session (the name shown in the prompt border, /resume and the sessions list). Use when the user asks Claude to rename this session or chat, or to give it a name. Under tmux it types `/rename <name>` into the session's own pane; otherwise it copies the command to the clipboard for the user to paste.
argument-hint: "<name>"
allowed-tools: Bash
---

# tmux-claude-rename - rename this session

`/rename` is a built-in CLI command, so the model can't run it directly. This
skill types it into the session's own tmux pane with `tmux send-keys`, which
the CLI handles exactly as if the user typed it. Slash commands run
immediately even while a turn is in progress, so there's no need to wait for
the turn to end.

Helper script: `~/.claude/skills/tmux-claude-rename/rename.py`

`$ARGUMENTS` is the new name, or a description of the session to derive one
from.

## Steps

1. **Pick the name.** Use lowercase words joined by dashes (`fix-ci`,
   `tax-forms`), ideally at most 2-3 words. If the user gave no name, derive
   one from what the session is about.

2. **Run the script:**

   ```
   ~/.claude/skills/tmux-claude-rename/rename.py <name>
   ```

   It finds the session's `~/.claude/sessions/<pid>.json` by walking up the
   process tree, takes the pane from that file's `tmux` field (or
   `$TMUX_PANE`), sends `C-u`, `/rename <name>` and `Enter`, then polls the
   JSON until `name` matches and `nameSource` is `user`.

3. **Report by exit code:**
   - `0`: renamed and verified. Say so in one line.
   - `2`: not under tmux, or the user had text typed in the prompt (the
     script won't clobber a draft). `/rename <name>` is on the clipboard;
     tell the user to paste it and press Enter.
   - `1`: sent but not verified (or bad name). Show the output.

## Notes

- Don't use Escape to clear the prompt: mid-turn it interrupts the running
  turn. `C-u` clears the line safely.
- Don't edit the sessions JSON directly; the CLI owns it and rewrites it.
- If the user starts typing in the same instant the keys are sent, the
  keystrokes can still mix. The draft check narrows but can't close that race.
