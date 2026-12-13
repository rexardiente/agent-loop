#!/usr/bin/env python3
"""PreToolUse(Bash): block direct `git push` to protected branches; agents ship through ship-pr.

Protected = main, master, the repo's default branch (origin/HEAD), .claude/ship-base and
every glob in .claude/protected-branches. Exit 2 blocks the call and tells the agent why.

Commands passed to `bash/sh/zsh/dash -c` and `eval` are checked too, and so are commands
behind wrappers such as `env`, `command`, `nohup`, `time`, `sudo`, `timeout` or `xargs`.
`gh api` writes that move a protected branch without a push are blocked as well: ref updates
(git/refs/heads/<protected>), the merges endpoint, contents commits and the GraphQL
mutations that merge, update refs or commit.
shortcut: reads the command with shlex, so a push hidden in a script file or an alias, or a
GraphQL mutation read from a file (`-F query=@m.graphql`, `--input`), gets through; on GitHub Free private repos nothing server-side stops it, so keep agents honest.
"""
import fnmatch, json, os, re, shlex, subprocess, sys

SEPARATORS = set("();<>|&")
SHELLS = {"bash", "sh", "zsh", "dash"}
WRAPPERS = {"env", "command", "builtin", "exec", "nohup", "time", "nice", "ionice", "sudo", "doas",
            "stdbuf", "timeout", "xargs", "caffeinate", "chronic", "unbuffer"}
GH_API_VALUE_OPTS = {"-X", "--method", "-H", "--header", "-f", "--raw-field", "-F", "--field",
                     "--input", "-q", "--jq", "-t", "--template", "--hostname", "--cache", "-p", "--preview"}
# Ways to switch off the git pre-push hook (scripts/install-git-hook.sh), which only acts when CLAUDECODE=1.
HOOK_TAMPER = re.compile(
    r"\bunset\s+(\w+\s+)*CLAUDECODE\b|-u\s*CLAUDECODE\b|--unset[= ]CLAUDECODE\b"
    # an assignment at the start of a command (FOO=1 CLAUDECODE=0 x, export/env CLAUDECODE=), not `grep CLAUDECODE=1`
    r"|(?:^|[;&|(\n])\s*(?:(?:export|env|declare|typeset|local|readonly)\s+(?:-\w+\s+)*)?(?:\w+=\S*\s+)*CLAUDECODE=")
# Ways to switch the hook off for good: hooks dir config (git config, GIT_CONFIG_* env), or the hook file itself.
HOOKS_OFF = re.compile(r"core\.hookspath|hooks/pre-push\b|install-git-hook\.sh\b.*--uninstall", re.I)
GRAPHQL_WRITES = re.compile(r"\b(mergePullRequest|enablePullRequestAutoMerge|updateRefs?|createCommitOnBranch|mergeBranch)\b")
PUSH_VALUE_OPTS = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
DYNAMIC = "dynamic"
GIT_VALUE_OPTS = {"-c", "--git-dir", "--work-tree", "--namespace"}


def git(d, *args):
    try:
        p = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, timeout=3)
        return p.stdout.strip() if p.returncode == 0 else ""
    except Exception:
        return ""


def opted(d):
    """Is d inside a repo that opted in to agent-loop (has an executable .claude/verify.sh)?"""
    top = git(d, "rev-parse", "--show-toplevel")
    return bool(top) and os.access(os.path.join(top, ".claude", "verify.sh"), os.X_OK)


def workspace_opted(d):
    """d is an opted-in repo, or a workspace folder with one (cloned or symlinked) one level down."""
    if git(d, "rev-parse", "--show-toplevel"):
        return opted(d)
    try:
        subs = [os.path.join(d, n) for n in os.listdir(d)]
    except OSError:
        return False
    return any(os.path.isdir(p) and opted(p) for p in subs)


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
    """Branch names a `git push <args>` would update; None means 'every branch',
    DYNAMIC means a target is only known at run time ($VAR, $(...), backticks)."""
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
        if "$" in dst or "`" in dst:
            return DYNAMIC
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


def unwrap(seg):
    """Drop env assignments and wrapper commands (with their options) in front of the real one.
    Returns (command, fed): fed is True when xargs appends arguments the guard never sees."""
    fed = False
    while seg:
        if "=" in seg[0] and not seg[0].startswith("-"):
            seg = seg[1:]  # FOO=1 git push
        elif os.path.basename(seg[0]) in WRAPPERS:
            fed = fed or os.path.basename(seg[0]) == "xargs"
            # Wrapper options vary (sudo -u x, timeout 60, xargs -I {}): jump to the next command
            # this guard knows; anything else behind a wrapper is not ours to check.
            rest = [k for k, a in enumerate(seg[1:], 1)
                    if os.path.basename(a) in ({"git", "gh", "eval"} | SHELLS | WRAPPERS)]
            seg = seg[rest[0]:] if rest else []
        else:
            return seg, fed
    return seg, fed


def gh_api_write(args, prot):
    """Why a `gh api <args>` call moves a protected branch, else None."""
    method, endpoint, has_body, k = None, None, False, 0
    while k < len(args):
        a = args[k]
        if a.startswith("-X") and len(a) > 2:  # -XDELETE: gh accepts the value stuck to the flag
            method = a[2:].upper()
            k += 1
            continue
        flag = a.split("=", 1)[0]
        if flag in GH_API_VALUE_OPTS:
            val = a.split("=", 1)[1] if "=" in a else (args[k + 1] if k + 1 < len(args) else "")
            if flag in ("-X", "--method"):
                method = val.upper()
            if flag in ("-f", "--raw-field", "-F", "--field", "--input"):
                has_body = True
            k += 1 if "=" in a else 2
            continue
        if not a.startswith("-") and endpoint is None:
            endpoint = a.lstrip("/")
        k += 1
    if endpoint is None:
        return None
    if endpoint == "graphql":
        m = GRAPHQL_WRITES.search(" ".join(args))
        return f"runs the GraphQL mutation {m.group(1)}" if m else None
    write = method in ("POST", "PUT", "PATCH", "DELETE") or (method is None and has_body)
    if not write:
        return None
    m = re.search(r"/git/refs/heads/(.+)$", endpoint)
    if m and any(fnmatch.fnmatchcase(m.group(1), p) for p in prot):
        return f"moves protected branch '{m.group(1)}' through the GitHub API"
    if re.search(r"/pulls/\d+/merge/?$", endpoint):
        return "merges a pull request through the GitHub API"
    if re.search(r"/merges/?$", endpoint):
        return "merges branches through the GitHub API"
    if re.search(r"/contents/", endpoint):
        return "commits files through the GitHub API"
    return None


def check(cmd, cwd):
    # Hook tampering is judged on the whole command, where agent-loop is in use (this repo, or a
    # workspace holding an opted-in repo). Pushes and merges below are judged per target repo.
    if workspace_opted(cwd):
        if HOOK_TAMPER.search(cmd):
            return "changes CLAUDECODE, which the git pre-push hook relies on"
        if HOOKS_OFF.search(cmd):
            return "touches the git pre-push hook or core.hooksPath; ask a person to change it"
    d = cwd
    for seg in segments(cmd):
        seg, fed = unwrap(seg)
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
        if os.path.basename(seg[0]) == "gh" and seg[1:3] == ["pr", "merge"]:
            if opted(d):
                return "merges a pull request directly; ship with the ship-pr skill, which merges routine changes and hands risky ones to a human"
            continue
        if os.path.basename(seg[0]) == "gh" and len(seg) > 1 and seg[1] == "api":
            if not opted(d):
                continue
            reason = gh_api_write(seg[2:], protected(d))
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
                if seg[j] == "-c" and j + 1 < len(seg) and seg[j + 1].lower().startswith("core.hookspath"):
                    return "overrides core.hooksPath, which switches off the git pre-push hook"
                j += 2
            else:
                j += 1
        if j >= len(seg) or seg[j] != "push" or not opted(gd):
            continue
        if "--no-verify" in seg[j + 1:]:
            return "skips git hooks (--no-verify)"
        targets = push_targets(seg[j + 1:], gd)
        if targets is None:
            return "pushes every branch (--all/--mirror)"
        if targets == DYNAMIC or fed:
            return "pushes to a branch only known at run time ($VAR, $(...) or xargs); name the branch"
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
