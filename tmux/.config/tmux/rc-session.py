#!/usr/bin/env python3
"""Read-only helpers for rc-watchdog.sh: facts about the live Claude Code process in a tmux pane.

  rc-session.py pane <pane_id>   one line: <pid> <sessionId> <bridge|none> <status> <name>
                                 (name last; it may contain spaces). Nothing if no live session maps to the pane.
  rc-session.py guard <pid>      prints why that process must not be restarted (background shell), or nothing
  rc-session.py message <pid>    prints the message for the resumed session listing the crons / /loop it must
                                 recreate (only those made by this process), or nothing
  rc-session.py cmd <pid>        prints the shell command that resumes it (needs `claude` alias, so run under zsh -i),
                                 or "UNSUPPORTED: <reason>" if its argv has flags a resume can't reproduce

Session files: ~/.claude/sessions/<pid>.json. Nothing here writes anything.
"""
import ctypes, glob, json, os, re, shlex, struct, subprocess, sys, time
from datetime import datetime, timezone

SESSIONS = os.path.expanduser("~/.claude/sessions")
PROJECTS = os.path.expanduser("~/.claude/projects")


def live_sessions():
    for f in glob.glob(os.path.join(SESSIONS, "*.json")):
        try:
            d = json.load(open(f))
            os.kill(d["pid"], 0)
        except Exception:
            continue
        yield d


def session_of_pid(pid):
    for d in live_sessions():
        if d["pid"] == pid:
            return d
    return None


def argv(pid):
    """Exact argv of a process (macOS KERN_PROCARGS2), or None."""
    libc = ctypes.CDLL(None)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        return None
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return None
    raw = buf.raw[: size.value]
    argc = struct.unpack("i", raw[:4])[0]
    rest = raw[4:]
    rest = rest[rest.index(b"\0"):].lstrip(b"\0")  # skip the exec path
    return [a.decode(errors="replace") for a in rest.split(b"\0")[:argc]]


def cmd_pane(pane):
    for d in live_sessions():
        if (d.get("tmux") or "").rsplit(".", 1)[-1] == pane:
            name = (d.get("name") or "-").replace("\n", " ")
            print(d["pid"], d.get("sessionId") or "-", d.get("bridgeSessionId") or "none",
                  d.get("status") or "-", name)
            return


VALUE_FLAGS = {"--resume", "-r", "--session-id", "-n", "--name"}
KEEP_FLAGS = {"--dangerously-skip-permissions"}
DROP_FLAGS = {"--enable-auto-mode", "--remote-control", "-c", "--continue"}  # alias / setting / resume cover these


def cmd_cmd(pid):
    d = session_of_pid(pid)
    a = argv(pid)
    if not d or not a:
        print("UNSUPPORTED: process or session file not found")
        return
    keep = []
    i = 1
    while i < len(a):
        x = a[i]
        if x in VALUE_FLAGS:
            i += 2
            continue
        if x.startswith("--") and "=" in x and x.split("=", 1)[0] in VALUE_FLAGS:
            i += 1
            continue
        if x in KEEP_FLAGS:
            keep.append(x)
        elif x in DROP_FLAGS:
            pass
        elif x.startswith("-"):
            print(f"UNSUPPORTED: flag {x}")
            return
        # anything else is the initial prompt: not repeated on resume
        i += 1
    parts = ["claude", "--resume", d["sessionId"]]
    if d.get("name"):
        parts += ["-n", d["name"]]
    parts += keep
    print(" ".join(shlex.quote(p) for p in parts))


def transcript(d):
    for f in glob.glob(os.path.join(PROJECTS, "*", d["sessionId"] + ".jsonl")):
        return f
    return None


def ts(s):
    try:
        return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
    except Exception:
        return 0


def oneshot_future(cron, created):
    """True if a pinned one-shot cron ('M H DoM Mon *') falls after now (within a year of creation)."""
    f = cron.split()
    if len(f) != 5 or not all(x.isdigit() for x in f[:4]):
        return True  # can't tell: assume still pending
    mi, h, dom, mon = map(int, f[:4])
    c = datetime.fromtimestamp(created)
    for year in (c.year, c.year + 1):
        try:
            t = datetime(year, mon, dom, h, mi).timestamp()
        except ValueError:
            continue
        if t >= created - 60:
            return t > time.time() - 120
    return False


def lost(pid):
    """What /exit would lose. Returns (blockers, crons, loop):
    blockers: reasons not to restart at all (a running background shell can't be recreated);
    crons: live CronCreate inputs made by THIS process (earlier processes' jobs died with them);
    loop: input of an active /loop ScheduleWakeup, or None."""
    blockers = []
    # Background shells / Monitors run as shell children of the claude process; MCP servers are excluded.
    try:
        out = subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True).stdout.split()
        for c in out:
            line = subprocess.run(["ps", "-o", "command=", "-p", c], capture_output=True, text=True).stdout.strip()
            prog = os.path.basename(line.split()[0]) if line else ""
            # Claude Code's own git fsmonitor daemon also runs under sh; it isn't a user shell.
            if "fsmonitor--daemon" in line:
                continue
            if prog.lstrip("-") in ("zsh", "bash", "sh") and "mcp" not in line.lower():
                blockers.append(f"background shell running (pid {c})")
                break
    except Exception as e:
        blockers.append(f"could not list child processes: {e}")

    d = session_of_pid(pid)
    t = transcript(d) if d else None
    if not t:
        blockers.append("transcript not found (can't tell which crons would be lost)")
        return blockers, [], None
    started = (d.get("startedAt") or 0) / 1000 - 5
    creates = {}   # tool_use id -> [created_ts, input, result_text]
    deletes = []
    wake = None    # (ts, input) of the newest ScheduleWakeup
    now = time.time()
    with open(t, errors="replace") as fh:
        for line in fh:
            if "Cron" not in line and "ScheduleWakeup" not in line and not (creates and "tool_result" in line):
                continue
            try:
                e = json.loads(line)
            except Exception:
                continue
            c = (e.get("message") or {}).get("content")
            if not isinstance(c, list):
                continue
            when = ts(e.get("timestamp", ""))
            for b in c:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "tool_use" and when >= started:
                    if b.get("name") == "CronCreate":
                        creates[b.get("id")] = [when, b.get("input") or {}, ""]
                    elif b.get("name") == "CronDelete":
                        deletes.append(json.dumps(b.get("input") or {}))
                    elif b.get("name") == "ScheduleWakeup":
                        wake = (when, b.get("input") or {})
                elif b.get("type") == "tool_result" and b.get("tool_use_id") in creates:
                    r = b.get("content")
                    creates[b["tool_use_id"]][2] = r if isinstance(r, str) else json.dumps(r)
    crons = []
    for created, inp, res in creates.values():
        ids = set(re.findall(r"[A-Za-z0-9_-]{6,}", res))
        if any(any(i in dl for i in ids) for dl in deletes):
            continue
        if not res or "error" in res.lower()[:200]:
            continue
        if inp.get("recurring", True):
            if now - created < 31 * 86400:
                crons.append(inp)
        elif oneshot_future(inp.get("cron", ""), created):
            crons.append(inp)
    loop = None
    if wake and not wake[1].get("stop"):
        if wake[0] + float(wake[1].get("delaySeconds") or 0) > now - 300:
            loop = wake[1]
    return blockers, crons, loop


def cmd_guard(pid):
    """Prints why the process must not be restarted, or nothing."""
    blockers, _, _ = lost(pid)
    if blockers:
        print("; ".join(blockers))


def cmd_message(pid):
    """Prints the one-line message telling the resumed session what to recreate, or nothing."""
    _, crons, loop = lost(pid)
    if not crons and not loop:
        return
    one = lambda x: " ".join(str(x).split())
    parts = ["[rc-watchdog] This session was just restarted (/exit, then claude --resume) to restore Remote Control.",
             "Session-only schedules died with the old process; recreate them now exactly as listed, then reply in one line."]
    if crons:
        parts.append("Check CronList first so you don't duplicate any. Recreate with CronCreate:")
        for n, c in enumerate(crons, 1):
            rec = "recurring" if c.get("recurring", True) else "one-shot (recurring: false)"
            parts.append(f'({n}) cron "{one(c.get("cron", ""))}", {rec}, prompt: <<<{one(c.get("prompt", ""))}>>>')
    if loop:
        parts.append(f'Your /loop was also running: call ScheduleWakeup again with delaySeconds {loop.get("delaySeconds")} '
                     f'and prompt <<<{one(loop.get("prompt", ""))}>>>.')
    print(" ".join(parts))


if __name__ == "__main__":
    op, arg = sys.argv[1], sys.argv[2]
    {"pane": cmd_pane, "guard": lambda a: cmd_guard(int(a)), "cmd": lambda a: cmd_cmd(int(a)),
     "message": lambda a: cmd_message(int(a))}[op](arg)
