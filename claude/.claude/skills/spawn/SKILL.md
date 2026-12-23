---
name: spawn
description: Start a fresh, unrelated interactive Claude session in its own tmux window, with a name and a topic the user gives, which the user then talks to directly. It gets only the user's words, no context from this conversation. The spawned session isn't tracked and doesn't report back.
argument-hint: "<task description>"
allowed-tools: Bash, Write
---

# spawn - run a subtask in its own interactive session

This starts a new, fresh, ordinary interactive Claude session in a window of the
`spawn` tmux session. It is unrelated to the current conversation: the user
gives it a name and a topic and takes it from there, in that window or through
its Remote Control link.

- Nothing records it except the window, and this session's report of its ID.
- It doesn't report back to this session.
- Nothing restarts it if its window closes or the machine reboots.

Helper script: `~/.claude/skills/spawn/spawn.py`

`$ARGUMENTS` is the task description.

## Steps

1. **Name the session.** Use lowercase words joined by dashes, ideally at most
   2 words (`fix-ci`, `tax-forms`), taken from the user's topic. The name is
   also the tmux window name, and the script refuses a name that already has a
   window in `spawn`.

2. **Write the initial prompt: the user's words, nothing else.**
   - Use the description as given. Fix obvious typos only. Don't interpret,
     expand or rephrase it.
   - Add nothing from this conversation: no background, facts, scope, plans,
     steps or rules, whether the user's standing rules or yours. The session
     is fresh on purpose; the user tells it the rest.
   - Append one line, so a handoff is possible: "Keep your state in
     `~/.local/state/spawn/<name>/STATE.md` and update it as you go."

3. **Launch.** Write the prompt to a file in the scratchpad, then run:

   ```
   python3 ~/.claude/skills/spawn/spawn.py --name <name> --prompt-file <file> [--cwd <dir>] [--wait] [--no-skip]
   ```

   Pass `--cwd ~/personal` unless the user names another directory. Don't
   rely on the default (this session's current directory, which may be some
   untrusted folder that leaves the session stuck on a trust prompt).

   Pass `--wait` when the user wants the session to wait for further
   instructions before acting: it appends a line telling the session to
   reply that it's ready and start only on the user's next message.

   Sessions start with `--dangerously-skip-permissions` by default. Pass
   `--no-skip` when the user asks for one that keeps the permission checks.

4. **Report** in a few lines: the session name, the tmux window, the open
   command and the session ID (nothing else records it).

## Later

- **Reopen** a closed window with its ID:
  `tmux new-window -d -t spawn: -n <name> -c <cwd> "zsh -ic 'claude --resume <uuid> -n <name> --dangerously-skip-permissions'"`
  (drop the flag for a session started with `--no-skip`).
- **Hand off** to a fresh session: start one with a prompt to read
  `~/.local/state/spawn/<name>/STATE.md` and continue.
- **Close** it by typing `/exit` into its window
  (`tmux send-keys -t spawn:<name> -l /exit`, then Enter), not by killing the
  window, and only when the user asks.
