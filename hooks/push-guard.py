#!/usr/bin/env python3
"""PreToolUse(Bash): block direct `git push` to protected branches; agents ship through ship-pr.

Protected = main, master, the repo's default branch (origin/HEAD), .claude/ship-base and
every glob in .claude/protected-branches. Exit 2 blocks the call and tells the agent why.

Commands passed to `bash/sh/zsh/dash -c` and `eval` are checked too.
shortcut: reads the command with shlex, so a push hidden in a script file or an alias gets
through; on GitHub Free private repos nothing server-side stops it, so keep agents honest.
"""
import fnmatch, json, os, shlex, subprocess, sys

SEPARATORS = set("();<>|&")
SHELLS = {"bash", "sh", "zsh", "dash"}
PUSH_VALUE_OPTS = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
GIT_VALUE_OPTS = {"-c", "--git-dir", "--work-tree", "--namespace"}


def git(d, *args):
    try:
        p = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, timeout=3)
        return p.stdout.strip() if p.returncode == 0 else ""
    except Exception:
        return ""


def protected(d):
    names = {"main", "master"}
    top = git(d, "rev-parse", "--show-toplevel")
    if not top:
        return names
    for f in ("ship-base", "protected-branches"):
        try:
            with open(os.path.join(top, ".claude", f)) as fh:
                names.update(l.strip() for l in fh if l.strip() and not l.strip().startswith("#"))
        except OSError:
            pass
    head = git(d, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD")
    if head:
        names.add(head.split("/", 1)[-1])
    return names


def push_targets(args, d):
    """Branch names a `git push <args>` would update; None means 'every branch'."""
    pos, k = [], 0
    while k < len(args):
        a = args[k]
        if a in ("--all", "--mirror", "--branches"):
            return None
        if a in PUSH_VALUE_OPTS:
            k += 2
            continue
        if not a.startswith("-"):
            pos.append(a)
        k += 1
    current = git(d, "rev-parse", "--abbrev-ref", "HEAD")
    refspecs = pos[1:]  # pos[0] is the remote
    if not refspecs:
        return [current]  # bare `git push [remote]` pushes the current branch
    out = []
    for r in refspecs:
        r = r.lstrip("+")
        dst = r.split(":", 1)[1] if ":" in r else r
        if dst in ("", "HEAD"):
            dst = current
        if dst.startswith("refs/heads/"):
            dst = dst[len("refs/heads/"):]
        out.append(dst)
    return out


def segments(cmd):
    for line in cmd.splitlines():
        lex = shlex.shlex(line, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        seg = []
        for tok in lex:
            if tok and set(tok) <= SEPARATORS:
                if seg:
                    yield seg
                seg = []
            else:
                seg.append(tok)
        if seg:
            yield seg


def nested(seg):
    """The command string run by `bash -c '...'` (also -lc, -ec, ...) or `eval ...`, else None."""
    name = os.path.basename(seg[0])
    if name == "eval":
        return " ".join(seg[1:])
    if name in SHELLS:
        for k, a in enumerate(seg[1:], 1):
            if a.startswith("-") and not a.startswith("--") and "c" in a[1:]:
                return seg[k + 1] if k + 1 < len(seg) else ""
    return None


def check(cmd, cwd):
    d = cwd
    for seg in segments(cmd):
        while seg and "=" in seg[0] and not seg[0].startswith("-"):
            seg = seg[1:]  # env assignments: FOO=1 git push
        if not seg:
            continue
        if seg[0] == "cd" and len(seg) > 1:
            d = os.path.join(d, os.path.expanduser(seg[1]))
            continue
        inner = nested(seg)
        if inner is not None:
            reason = check(inner, d)
            if reason:
                return reason
            continue
        if os.path.basename(seg[0]) != "git":
            continue
        gd, j = d, 1
        while j < len(seg) and seg[j].startswith("-"):
            if seg[j] == "-C" and j + 1 < len(seg):
                gd = os.path.join(d, os.path.expanduser(seg[j + 1]))
                j += 2
            elif seg[j] in GIT_VALUE_OPTS:
                j += 2
            else:
                j += 1
        if j >= len(seg) or seg[j] != "push":
            continue
        targets = push_targets(seg[j + 1:], gd)
        if targets is None:
            return "pushes every branch (--all/--mirror)"
        prot = protected(gd)
        for t in targets:
            if any(fnmatch.fnmatchcase(t, p) for p in prot):
                return f"pushes to protected branch '{t}'"
    return None


def main():
    try:
        data = json.load(sys.stdin)
        cmd = (data.get("tool_input") or {}).get("command") or ""
        reason = check(cmd, data.get("cwd") or os.getcwd())
    except (ValueError, TypeError):
        return 0  # unparseable command (e.g. unbalanced quotes): let the shell report it
    if reason:
        print(f"agent-loop: blocked, this {reason}. Push a feature branch and ship with the ship-pr skill.",
              file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
