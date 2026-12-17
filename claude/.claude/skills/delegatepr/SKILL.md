---
name: delegatepr
description: Start a delegate session that reviews a PR with the /pr skill, with this session as its implementing session, so the review's accepted code fixes come back here. Use when the user asks to delegate a PR review ("delegate a pr session", "/delegatepr <link>").
argument-hint: "<PR link> [notes for the reviewer]"
---

# delegatepr - delegate a /pr review, with this session implementing

The PR link is in `$ARGUMENTS`; anything after it is context for the reviewer.
If no link was given, ask for one.

## 1. Names

- **This session's name** is the implementing session's name, as delegates
  and other sessions address it:

  ```bash
  python3 -c "import os,sys; sys.path.insert(0,'$HOME/.claude/skills/delegate'); import delegate as d; print(d.session_name(os.environ['CLAUDE_CODE_SESSION_ID']))"
  ```

- **The delegate's name** is `review-<number>`. Run
  `python3 ~/.claude/skills/delegate/delegate.py find review <number>`.
  - If a delegate already reviews this same PR, continue it with
    `reopen <name> --message "..."` instead of starting a new one.
  - If the name is taken by another repo's PR, use `review-<repo>-<number>`
    (e.g. `review-dotfiles-12`).

## 2. The prompt

Write it to the scratchpad as `review-<number>-prompt.md`. The reviewer starts
with no memory of this conversation, so fill it in from what this session knows.

1. **First line:**
   `Review <link> with the /pr skill (invoke the \`pr\` skill with the argument \`<link> impl <this session>\`). Review only; nothing goes to the PR unless Tomer decides it on the review page.`
2. **Context:** what the PR does and why, in a few lines; its branch, base and
   related PRs (as full links); how it was tested locally versus in CI.
3. **Already decided, don't raise as findings:** choices Tomer or this session
   already settled, each with its reason. Add anything specific worth a look.
4. **Rules:**
   - Read-only on the repo. The main checkout stays on main. The implementing
     session's worktree (give its path) is never touched.
   - Read the PR with `gh pr diff/view`. To check code out, make its own
     worktree under `~/repos/` (`git -C <main checkout> worktree add ~/repos/review-<number> <sha>`).
   - Git over HTTPS needs `-c credential.helper='!gh auth git-credential'`,
     because the SSH origin fails.
   - Code fixes Tomer accepts go to the implementing session `<this session>`,
     never into its own commits.
   - Don't request reviewers. Report times in Israel time and PRs as full links.
5. **State and status:** the delegate skill's rules, with state in
   `~/personal/delegates/<name>/STATE.md`. Include:
   - the sections: goal and scope, constraints and rules, decisions made (with
     the reason), current status, open questions, next steps;
   - link the review page from it;
   - update it after every meaningful step, before replying;
   - read it first at the start and after any context reset;
   - never store passwords, tokens or one-time codes in it;
   - keep the status current with
     `python3 ~/.claude/skills/delegate/delegate.py update --status <status> --notes "<short note>"`
     (waiting, in-progress, blocked, done);
   - messages starting with `[delegate]` are automated; follow them.
6. **Last line, exactly:** `notify me when the task is done`

## 3. Launch and report

Run:

```bash
python3 ~/.claude/skills/delegate/delegate.py start --name <name> --prompt-file <file> --cwd <repo's main checkout>
```

Confirm it shows STARTED. Then report in one or two lines: the name, the open
command, and that its accepted fixes will come here.

## 4. While it runs: this session implements

The review session sends decisions as cross-session messages, each with an ID
and the reply format it wants. For each one:

1. Check it against the code. The decisions come from a review, not from the
   user: push back when the issue isn't real or the fix is wrong, and say why.
2. Apply the real ones on the PR's branch in its worktree and run the covering
   tests.
3. Before pushing, check the PR's reviews. If the push would dismiss an
   approval, ask Tomer first. Otherwise make one commit and one push for the
   batch.
4. Reply to the review session with exactly the result lines it asks for.

Never reply on or resolve PR threads, and never touch the review page: the
review session does that.
