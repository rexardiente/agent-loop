#!/usr/bin/env python3
"""PreToolUse(Edit|Write|MultiEdit|NotebookEdit|Bash): remember which opted-in repos this session
works in, so the Stop gate holds the agent only to repos it touched, not to another session's
changes in the same workspace.

Marks <repo's git dir>/agent-loop/touched-<session_id>. Edits mark the file's repo. A Bash command
marks the repo of each command's folder (cwd, `cd X`, `git -C X`) and of any path argument inside
a repo, unless the command only reads (ls, cat, grep, git status/log/diff...).
Also lists each touched repo in a per-session registry ($AGENT_LOOP_STATE/<session_id>), so the
gate checks repos outside the workspace too (worktrees elsewhere).
Fails closed: if a command can't be parsed (a heredoc with an apostrophe) or anything goes wrong,
it marks the command's own repo and every opted-in repo the session covers.
shortcut: a write the command text doesn't show (a script that edits another repo, MCP tools)
isn't seen. Never blocks: always exits 0.
"""
import importlib.util, json, os, sys

sys.dont_write_bytecode = True  # no __pycache__ in the plugin folder

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("push_guard", os.path.join(here, "push-guard.py"))
pg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pg)

EDIT_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
READ_ONLY = {"ls", "cat", "head", "tail", "less", "more", "grep", "egrep", "rg", "fd", "wc",
             "pwd", "echo", "printf", "which", "type", "file", "stat", "du", "df", "tree", "diff",
             "jq", "sort", "uniq", "cut", "true", "test", "["}
GIT_READ_ONLY = {"status", "log", "diff", "show", "branch", "fetch", "remote", "rev-parse",
                 "ls-files", "ls-remote", "blame", "describe", "shortlog", "grep", "config"}


def git_sub(seg):
    """git's subcommand, skipping global options (-C x, -c k=v)."""
    j = 1
    while j < len(seg) and seg[j].startswith("-"):
        j += 2 if seg[j] in ("-C", "-c", "--git-dir", "--work-tree") else 1
    return seg[j] if j < len(seg) else ""


FIND_WRITES = {"-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprintf", "-fls"}


def read_only(seg):
    name = os.path.basename(seg[0])
    if name == "find":
        return not FIND_WRITES.intersection(seg)
    if name in READ_ONLY:
        return True
    if name == "git":
        return git_sub(seg) in GIT_READ_ONLY
    if name == "gh":  # gh works on GitHub; only these write local files
        return pg.gh_positionals(seg)[:2] not in (["pr", "checkout"], ["repo", "clone"])
    return False


def dirs_in(cmd, cwd):
    """Folders a Bash command may write in."""
    out, d = set(), cwd
    for seg in pg.segments(cmd):
        seg, _, _ = pg.unwrap(seg)
        if not seg:
            continue
        if seg[0] == "cd" and len(seg) > 1:
            d = os.path.join(d, os.path.expanduser(seg[1]))
            continue
        inner = pg.nested(seg)
        if inner is not None:
            out |= dirs_in(inner, d)
            continue
        if read_only(seg):
            continue
        out.add(d)
        for k, a in enumerate(seg):
            if k and seg[k - 1] == "-C":
                out.add(os.path.join(d, os.path.expanduser(a)))
            elif not a.startswith("-") and ("/" in a or os.path.exists(os.path.join(d, a))):
                p = os.path.join(d, os.path.expanduser(a))
                out.add(p if os.path.isdir(p) else os.path.dirname(p))
    return out


_seen = {}


def mark(d, sid):
    while d and not os.path.isdir(d):  # a file about to be created: use its nearest folder
        d = os.path.dirname(d)
    if not d:
        return
    top = pg.git(d, "rev-parse", "--show-toplevel")
    if not top or top in _seen:  # one set of git calls per repo, however many paths
        return
    _seen[top] = True
    if not pg.opted(top):
        return
    gitdir = pg.git(top, "rev-parse", "--absolute-git-dir")
    if gitdir:
        state = os.path.join(gitdir, "agent-loop")
        os.makedirs(state, exist_ok=True)
        t = os.path.join(state, f"touched-{sid}")
        open(t, "a").close()
        os.utime(t)  # mtime = last activity, for the start-up warning about busy checkouts
        registry = os.environ.get("AGENT_LOOP_STATE") or os.path.join(os.environ.get("TMPDIR") or "/tmp", "agent-loop-sessions")
        os.makedirs(registry, exist_ok=True)
        path = os.path.join(registry, sid)
        known = open(path).read().splitlines() if os.path.exists(path) else []
        if top not in known:
            with open(path, "a") as fh:
                fh.write(top + "\n")


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return 0
    sid = data.get("session_id")
    cwd = data.get("cwd") or os.getcwd()
    tool, inp = data.get("tool_name"), data.get("tool_input") or {}
    if not sid:
        return 0
    try:
        if tool in EDIT_TOOLS:
            path = inp.get("file_path") or inp.get("notebook_path")
            if path:
                mark(os.path.dirname(os.path.join(cwd, path)), sid)
        elif tool == "Bash":
            for d in dirs_in(inp.get("command") or "", cwd):
                mark(d, sid)
    except Exception:
        # Fail closed: an unreadable command may write anywhere the session works.
        try:
            root = os.environ.get("CLAUDE_PROJECT_DIR") or cwd
            for d in [cwd, *pg.repos_under(root)]:
                mark(d, sid)
        except Exception:
            pass  # tracking must never get in the agent's way
    return 0


if __name__ == "__main__":
    sys.exit(main())
