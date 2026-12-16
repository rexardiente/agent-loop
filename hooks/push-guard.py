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
# A person allows merges for one session by starting it with AGENT_LOOP_ALLOW_MERGE=1. The guard reads
# Claude Code's own environment, which no command the agent runs can change.
ALLOW_MERGE = os.environ.get("AGENT_LOOP_ALLOW_MERGE") == "1"
SWITCH = "AGENT_LOOP_ALLOW_MERGE"
# Same for changing a registered local-only setup (onboard-repo's prove.sh --register).
ALLOW_SETUP = os.environ.get("AGENT_LOOP_ALLOW_SETUP") == "1"
SWITCHES = (SWITCH, "AGENT_LOOP_ALLOW_SETUP")
SETUP_NAMES = r"(?:verify\.sh|risky-paths|ship-base|size-limits|protected-branches|worktree-setup\.sh|reviewers)"
# A setup file, the marker, or the .claude folder itself (rm -rf .claude, .claude/*), but not
# a path inside it such as .claude/worktrees/x.
SETUP_MENTION = re.compile(r"\.claude/" + SETUP_NAMES + r"\b|agent-loop/setup\b|\.claude/?(?![\w/.-])")
# A command that mentions a setup file and would delete, move, overwrite or loosen it. Running or
# reading verify.sh (bash .claude/verify.sh 2>&1 | tail) stays allowed.
SETUP_WRITE = re.compile(
    r"\b(rm|mv|unlink|truncate|chmod|tee|ln)\b|\bsed\s+(-\w+\s+)*-i|\bperl\s+-\w*i|\bgit\s+(rm|checkout|restore|stash)\b"
    r"|\bcp\b[^;&|]*\.claude/" + SETUP_NAMES + r"\s*($|[;&|)])|>\s*['\"]?[^\s;&|]*\.claude/" + SETUP_NAMES)
# git clean -x/-X deletes ignored files, a local setup included.
CLEAN_IGNORED = re.compile(r"\bgit\b[^;&|]*\bclean\b[^;&|]*\s-\w*[xX]")
HOOKS_OFF = re.compile(r"core\.hookspath|hooks/pre-push\b|install-git-hook\.sh\b.*--uninstall", re.I)
GRAPHQL_WRITES = re.compile(r"\b(mergePullRequest|enablePullRequestAutoMerge|updateRefs?|createCommitOnBranch|mergeBranch)\b")
TAMPER = "can switch off the git pre-push hook"
PUSH_VALUE_OPTS = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
DYNAMIC = "dynamic"
GIT_VALUE_OPTS = {"-c", "--git-dir", "--work-tree", "--namespace"}


def git(d, *args):
    try:
        p = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, timeout=3)
        return p.stdout.strip() if p.returncode == 0 else ""
    except Exception:
        return ""


def setup_path(top, name):
    """top's .claude/<name>; a worktree without it uses the main checkout's (local-only setups
    are git-ignored and never reach worktrees). Same rule as setup_file in repos.sh."""
    p = os.path.join(top, ".claude", name)
    if not os.path.exists(p):
        common = git(top, "rev-parse", "--path-format=absolute", "--git-common-dir")
        q = os.path.join(os.path.dirname(common), ".claude", name) if common else p
        if os.path.exists(q):
            return q
    return p


def marker(top):
    """The registered-local-setup marker (setup_marker in repos.sh), or None outside a repo."""
    common = git(top, "rev-parse", "--path-format=absolute", "--git-common-dir")
    return os.path.join(common, "agent-loop", "setup") if common else None


def locked(*dirs):
    """A repo at or one level below these folders has a registered local setup."""
    return any(os.path.exists(marker(r) or "/nonexistent") for d in dirs if d for r in repos_under(d))


def setup_change(tool_input, cwd, root):
    """Why this call changes a registered local setup, or None."""
    if ALLOW_SETUP:
        return None
    path = tool_input.get("file_path") or tool_input.get("notebook_path")
    if path:
        if SETUP_MENTION.search(path.replace(os.sep, "/")):
            repo = os.path.dirname(os.path.dirname(os.path.abspath(path)))
            if "agent-loop/setup" in path or locked(repo):
                return f"edits {path}"
        return None
    cmd = tool_input.get("command") or ""
    # Judged per command segment, so `bash .claude/verify.sh 2>&1 | tee log` stays allowed.
    hit = ("deletes git-ignored files, agent-loop's local setup among them" if CLEAN_IGNORED.search(cmd) else
           "changes agent-loop's local setup files"
           if any(SETUP_MENTION.search(s) and SETUP_WRITE.search(s) for s in re.split(r"[;&|\n]+|\$\(", cmd)) else None)
    return hit if hit and locked(cwd, root) else None


def opted(d):
    """Is d inside a repo that opted in to agent-loop? Opted in = .claude/verify.sh exists (any
    mode) or is on the remote default or develop branch, so deleting it or chmod -x doesn't switch
    rules off."""
    top = git(d, "rev-parse", "--show-toplevel")
    if not top:
        return False
    if os.path.exists(setup_path(top, "verify.sh")) or os.path.exists(marker(top) or "/nonexistent"):
        return True
    # On the remote's default branch, or on a git-flow integration branch (verify.sh reaches
    # origin/development long before a release brings it to main).
    return any(subprocess.run(["git", "-C", top, "cat-file", "-e", f"{ref}:.claude/verify.sh"],
                              capture_output=True).returncode == 0
               for ref in ("origin/HEAD", "origin/development", "origin/develop"))


def repos_under(base):
    """The repo base is in, plus independent repos one level down (cloned or symlinked); a
    workspace root may itself be a repo. Same rule as hooks/repos.sh."""
    out, own = [], git(base, "rev-parse", "--show-toplevel")
    if own:
        out.append(own)
    try:
        names = sorted(os.listdir(base))
    except OSError:
        names = []
    for n in names:
        p = os.path.join(base, n)
        if not os.path.isdir(p):
            continue
        sub = git(p, "rev-parse", "--show-toplevel")
        if sub and sub != own and sub == os.path.realpath(p):
            out.append(p)
    return out


def workspace_opted(d):
    """agent-loop is in use at d: d's repo or a repo one level down opted in."""
    return any(opted(r) for r in repos_under(d))


def slug(path):
    """owner/name of a repo's origin remote, lowercased, or None."""
    m = re.search(r"[:/]([^/:]+/[^/]+?)(?:\.git)?/?$", git(path, "remote", "get-url", "origin"))
    return m.group(1).lower() if m else None


def opted_by_slug(*bases):
    """owner/name -> local path, for every opted-in repo visible from these folders."""
    found = {}
    for b in bases:
        for r in repos_under(b):
            if opted(r):
                s_ = slug(r)
                if s_:
                    found.setdefault(s_, r)
    return found


def named_repo(seg, env):
    """The repo a gh command names (-R/--repo, GH_REPO, a PR URL, repos/OWNER/NAME/ in an API
    path) as owner/name, the string itself if it is only known at run time, or None."""
    named = env.get("GH_REPO")
    for k, a in enumerate(seg):
        if a in ("-R", "--repo") and k + 1 < len(seg):
            named = seg[k + 1]
        elif a.startswith("--repo="):
            named = a.split("=", 1)[1]
        elif a.startswith("-R") and len(a) > 2:
            named = a[2:]
        else:
            m = re.search(r"github\.com/([^/\s]+/[^/\s]+)/pull/", a) or re.match(r"/?repos/([^/\s]+/[^/\s]+)/", a)
            if m:
                named = m.group(1)
    if named is None:
        return None
    if "$" in named or "`" in named:
        return named
    return "/".join(named.rstrip("/").split("/")[-2:]).lower()  # drop an optional HOST/


def gh_target(seg, env, d, root):
    """(applies, path): does a gh command fall under agent-loop, and which local repo decides
    the protected branches."""
    named = named_repo(seg, env)
    if "graphql" in gh_positionals(seg):
        named = "$graphql"  # node IDs, no repo name: can't tell which repo, so be strict
    if named is None:
        return opted(d), d
    if "$" in named or "`" in named:
        return workspace_opted(root) or workspace_opted(d), d  # can't tell which repo: be strict
    path = opted_by_slug(root, d).get(named)
    return (path is not None), (path or d)


def protected(d):
    names = {"main", "master"}
    top = git(d, "rev-parse", "--show-toplevel")
    if not top:
        return names
    for f in ("ship-base", "protected-branches"):
        try:
            with open(setup_path(top, f)) as fh:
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
    Returns (command, fed, env): fed is True when xargs appends arguments the guard never sees;
    env holds assignments in front of the command (GH_REPO=...)."""
    fed, env = False, {}
    while seg:
        if "=" in seg[0] and not seg[0].startswith("-"):
            k_, v_ = seg[0].split("=", 1)
            env[k_] = v_
            seg = seg[1:]  # FOO=1 git push
        elif os.path.basename(seg[0]) in WRAPPERS:
            fed = fed or os.path.basename(seg[0]) == "xargs"
            # Wrapper options vary (sudo -u x, timeout 60, xargs -I {}): jump to the next command
            # this guard knows; anything else behind a wrapper is not ours to check.
            rest = [k for k, a in enumerate(seg[1:], 1)
                    if os.path.basename(a) in ({"git", "gh", "eval"} | SHELLS | WRAPPERS)]
            seg = seg[rest[0]:] if rest else []
        else:
            return seg, fed, env
    return seg, fed, env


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


def gh_positionals(seg):
    """gh's subcommand words, skipping flags and their values (-R x)."""
    out, k = [], 1
    while k < len(seg):
        a = seg[k]
        if a in ("-R", "--repo"):
            k += 2
            continue
        if not a.startswith("-"):
            out.append(a)
        k += 1
    return out


def plain_search(cmd):
    """A single grep or rg and nothing else, so it can only read. Anything that could run or
    write more doesn't count: rg --pre, substitutions, redirects, and # (shlex drops what follows it)."""
    if re.search(r"[\n`#${<>]", cmd):
        return False
    try:
        segs = list(segments(cmd))
    except ValueError:
        return False
    return (len(segs) == 1 and segs[0][0] in ("grep", "egrep", "fgrep", "rg")
            and not any(a.startswith("--pre") for a in segs[0]))


def check(cmd, cwd, root=None):
    # Hook tampering is judged on the whole command, where agent-loop is in use (this repo, or a
    # workspace holding an opted-in repo). Pushes and merges below are judged per target repo.
    root = root or os.environ.get("CLAUDE_PROJECT_DIR") or cwd  # the session's folder
    # Pattern first: the workspace scan costs git calls per repo, so only pay it when needed.
    hit = HOOK_TAMPER.search(cmd) or HOOKS_OFF.search(cmd)
    if hit and not plain_search(cmd) and (workspace_opted(root) or workspace_opted(cwd)):
        return f"{TAMPER} (matched: {' '.join(hit.group(0).split())[:80]})"
    # GH_REPO set anywhere in the command (export GH_REPO=..; env GH_REPO=.. gh ..) counts.
    m = re.search(r"\bGH_REPO=['\"]?([^\s;&|'\"]+)", cmd)
    gh_repo = m.group(1) if m else None
    d = cwd
    for seg in segments(cmd):
        seg, fed, env = unwrap(seg)
        if gh_repo and "GH_REPO" not in env:
            env["GH_REPO"] = gh_repo
        if not seg:
            continue
        if seg[0] == "cd" and len(seg) > 1:
            d = os.path.join(d, os.path.expanduser(seg[1]))
            continue
        inner = nested(seg)
        if inner is not None:
            reason = check(inner, d, root)
            if reason:
                return reason
            continue
        if os.path.basename(seg[0]) == "gh" and gh_positionals(seg)[:2] == ["pr", "merge"]:
            if not ALLOW_MERGE and gh_target(seg, env, d, root)[0]:
                return "merges a pull request directly; ship with the ship-pr skill, which merges routine changes and hands risky ones to a human"
            continue
        if os.path.basename(seg[0]) == "gh" and gh_positionals(seg)[:1] == ["api"]:
            applies, path = gh_target(seg, env, d, root)
            if not applies:
                continue
            reason = gh_api_write(seg[seg.index("api") + 1:], protected(path))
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
        tool_input = data.get("tool_input") or {}
        # Only a person may turn the merge switch on: block any command or file edit that names it.
        # shortcut: also blocks editing agent-loop's own docs with the plugin on; spelling the name in
        # pieces gets past it, which only a hostile agent would do.
        named = next((s for s in SWITCHES if s in json.dumps(tool_input)), None)
        if named:
            print(f"agent-loop: blocked, this mentions {named}, which only a person may set "
                  "(by starting the session with it).", file=sys.stderr)
            return 2
        cwd = data.get("cwd") or os.getcwd()
        why = setup_change(tool_input, cwd, os.environ.get("CLAUDE_PROJECT_DIR") or cwd)
        if why:
            print(f"agent-loop: blocked, this {why}. That setup is local to this machine and only a person "
                  "may change it; to allow it for one session, start it with AGENT_LOOP_ALLOW_SETUP=1.",
                  file=sys.stderr)
            return 2
        cmd = tool_input.get("command") or ""
        reason = check(cmd, cwd)
    except (ValueError, TypeError):
        return 0  # unparseable command (e.g. unbalanced quotes): let the shell report it
    if reason and reason.startswith(TAMPER):
        print(f"agent-loop: blocked, this {reason}. Only a person may change that hook. If you are only writing "
              "notes or docs that mention it, use the Edit or Write tool: shell text can't be told apart from "
              "a command that runs.", file=sys.stderr)
        return 2
    if reason:
        hint = (" A person can allow merges for one session by starting it with "
                f"{SWITCH}=1." if "merges a pull request directly" in reason else "")
        print(f"agent-loop: blocked, this {reason}. Push a feature branch and ship with the ship-pr skill.{hint}",
              file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
