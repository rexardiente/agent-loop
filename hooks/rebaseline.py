#!/usr/bin/env python3
"""PostToolUse(Bash): when a command moves a repo to someone else's work (git checkout/switch,
gh pr checkout, git pull, git worktree add...), make that the session's new starting point, so a
reviewer isn't held to a teammate's failing PR. The session stays held to the work it creates.

A repo is re-snapshotted only when all of these hold:
  1. HEAD moved since the last command (or the repo is new to the session, e.g. a new worktree);
  2. the working tree is clean: none of the agent's uncommitted edits ride along;
  3. the new HEAD is on a remote ref: someone pushed it, it isn't the session's local work;
  4. no commit in the jump was committed by this git user since the session started, so
     `git commit -m x && git push` can't bless the agent's own commit.
Otherwise it only records the new HEAD. Never blocks: always exits 0.
shortcut: a reviewer who edits a teammate's already-failing branch is still held to the whole
branch's checks (the gate can't tell which failure is whose).
"""
import importlib.util, json, os, subprocess, sys

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(here, file))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tt = load("track_touched", "track-touched.py")
pg = tt.pg  # the push-guard module track-touched already loaded


def git(d, *args):
    p = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else None


def fingerprint(root):
    """Same fingerprint the gate uses (hooks/repos.sh), so equal states compare equal."""
    p = subprocess.run(["bash", "-c", '. "$1/repos.sh"; fingerprint "$2"', "_", here, root],
                       capture_output=True, text=True)
    return p.stdout.strip()


def identities(top):
    """Emails this git user commits as: env (GIT_COMMITTER_EMAIL, ...) and config both count."""
    out = set()
    for var in ("GIT_COMMITTER_IDENT", "GIT_AUTHOR_IDENT"):
        ident = git(top, "var", var) or ""
        if "<" in ident and ">" in ident:
            out.add(ident[ident.index("<") + 1:ident.index(">")])
    return out


def own_commits(top, old, new, since):
    """Did this user commit anything in the jump during the session? Unknown identity -> yes."""
    me = identities(top)
    if not me:
        return True
    # Moving forward (pull): just the new commits. Jumping elsewhere (checkout a PR): the new
    # branch's history, where the time filter keeps only commits made during the session.
    forward = old and git(top, "merge-base", "--is-ancestor", old, new) is not None
    rng = f"{old}..{new}" if forward else new
    log = git(top, "log", "--format=%ce %ae %ct", rng, "-n", "500") or ""
    for line in log.splitlines():
        parts = line.split(" ")
        if len(parts) == 3 and (parts[0] in me or parts[1] in me) and parts[2].isdigit() and int(parts[2]) >= since:
            return True
    return False


def on_remote(top, new):
    """Someone pushed this commit: a remote-tracking branch has it, or it's a tip on origin
    (GitHub's refs/pull/N/head, for fork or merged PRs that gh fetched without a branch)."""
    if git(top, "branch", "-r", "--contains", new):
        return True
    tips = git(top, "ls-remote", "origin") or ""
    return any(line.split("\t", 1)[0] == new for line in tips.splitlines())


def session_start(sid):
    registry = os.environ.get("AGENT_LOOP_STATE") or os.path.join(os.environ.get("TMPDIR") or "/tmp", "agent-loop-sessions")
    try:
        return int(open(os.path.join(registry, f"{sid}.start")).read().strip())
    except (OSError, ValueError):
        return 0  # unknown session start: every commit by this user counts as the session's own


def consider(top, sid, since):
    """If HEAD moved onto someone else's pushed work, make it the session's starting point."""
    gitdir = git(top, "rev-parse", "--absolute-git-dir")
    new = git(top, "rev-parse", "-q", "--verify", "HEAD")
    if not gitdir or not new:
        return
    state = os.path.join(gitdir, "agent-loop")
    os.makedirs(state, exist_ok=True)
    head_file = os.path.join(state, f"head-{sid}")
    old = open(head_file).read().strip() if os.path.exists(head_file) else None
    if old == new:
        return
    with open(head_file, "w") as fh:
        fh.write(new + "\n")
    if git(top, "status", "--porcelain") != "":
        return  # the agent's uncommitted edits ride along: nothing to bless
    if on_remote(top, new) and not own_commits(top, old, new, since):
        with open(os.path.join(state, f"baseline-{sid}"), "w") as fh:
            fh.write(fingerprint(top) + "\n")
        try:
            os.remove(os.path.join(state, f"fails-{sid}"))
        except OSError:
            pass


def main():
    # Catch-up mode, called by verify-gate.sh: covers moves the PostToolUse hook never saw
    # (a command that failed after its checkout, a script, a hook timeout).
    if len(sys.argv) == 5 and sys.argv[1] == "--repo" and sys.argv[3] == "--session":
        top, sid = sys.argv[2], sys.argv[4]
        if pg.opted(top):
            consider(top, sid, session_start(sid))
        return 0
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return 0
    sid = data.get("session_id")
    if not sid or data.get("tool_name") != "Bash":
        return 0
    cwd = data.get("cwd") or os.getcwd()
    cmd = (data.get("tool_input") or {}).get("command") or ""
    since = session_start(sid)
    try:
        dirs = tt.dirs_in(cmd, cwd)
    except Exception:
        return 0
    seen = set()
    for d in dirs:
        while d and not os.path.isdir(d):
            d = os.path.dirname(d)
        top = git(d, "rev-parse", "--show-toplevel") if d else None
        if not top or top in seen or not pg.opted(top):
            continue
        seen.add(top)
        consider(top, sid, since)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)  # never get in the agent's way
