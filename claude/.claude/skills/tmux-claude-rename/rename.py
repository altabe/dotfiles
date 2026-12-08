#!/usr/bin/env python3
"""Rename the running Claude Code session by typing `/rename <name>` into its
own tmux pane. Falls back to copying the command to the clipboard.

Usage: rename.py <name>
Exit codes: 0 renamed and verified; 2 copied to clipboard (user must paste);
1 error / not verified.
"""
import json, os, re, subprocess, sys, time

SESS = os.path.expanduser("~/.claude/sessions")


def own_session():
    """Walk up the process tree to the CLI pid that owns a sessions/<pid>.json."""
    pid = os.getpid()
    for _ in range(15):
        path = os.path.join(SESS, f"{pid}.json")
        if os.path.exists(path):
            return path
        out = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)],
                             capture_output=True, text=True).stdout.strip()
        if not out or out in ("0", "1"):
            return None
        pid = int(out)
    return None


def read(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def clipboard(cmd, why):
    subprocess.run(["pbcopy"], input=cmd.encode(), check=True)
    print(f"CLIPBOARD: {why}. Copied `{cmd}` to the clipboard; paste it into "
          "the prompt and press Enter.")
    sys.exit(2)


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", sys.argv[1]):
        sys.exit("usage: rename.py <lowercase-words-joined-by-dashes>")
    name = sys.argv[1]
    cmd = f"/rename {name}"

    sess = own_session()
    data = read(sess) if sess else {}
    # Prefer the pane the CLI itself recorded ("session:@win.%pane"), else $TMUX_PANE.
    pane = (data.get("tmux") or "").rpartition(".")[2] or os.environ.get("TMUX_PANE")
    if not pane:
        clipboard(cmd, "not running under tmux")

    # Don't clobber a half-typed draft: if the prompt line has text, bail out.
    screen = subprocess.run(["tmux", "capture-pane", "-p", "-J", "-t", pane],
                            capture_output=True, text=True).stdout
    prompt = [l for l in screen.splitlines() if l.lstrip().startswith("❯")]
    if prompt and prompt[-1].lstrip()[1:].strip():
        clipboard(cmd, "the prompt line already has typed text")

    # C-u clears any stray text that slipped in; then type the command and submit.
    for keys in (["C-u"], ["-l", cmd], ["Enter"]):
        subprocess.run(["tmux", "send-keys", "-t", pane, *keys], check=True)

    if not sess:
        print(f"SENT `{cmd}` to pane {pane}; no sessions JSON found to verify.")
        sys.exit(1)
    for _ in range(20):
        time.sleep(0.5)
        d = read(sess)
        if d.get("name") == name and d.get("nameSource") == "user":
            print(f"RENAMED to {name} (pane {pane}, {os.path.basename(sess)})")
            return
    d = read(sess)
    print(f"SENT `{cmd}` to pane {pane} but not verified: "
          f"name={d.get('name')!r} nameSource={d.get('nameSource')!r}")
    sys.exit(1)


main()
