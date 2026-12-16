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
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{"}  # shell words in front of a command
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
HOOKS_OFF = re.compile(r"core\.hookspath|hooks/(?:pre-push|agent-loop-push-guard)\b|install-git-hook\.sh\b.*--uninstall", re.I)
GRAPHQL_WRITES = re.compile(r"\b(mergePullRequest|enablePullRequestAutoMerge|updateRefs?|createCommitOnBranch|mergeBranch)\b")
GH_MERGE_VALUE_OPTS = {"-R", "--repo", "-b", "--body", "-F", "--body-file", "-t", "--subject", "-A", "--author-email",
                       "--match-head-commit"}
MERGE_UNCLEAR = "merges a pull request without a clear target"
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
        r = re.sub(r"\$\{[^}]*\}", "$", r.lstrip("+"))  # the ":" in ${B:-main} doesn't split a refspec
        dst = r.split(":", 1)[1] if ":" in r else r
        if "$" in dst or "`" in dst:
            return DYNAMIC
        if dst in ("", "HEAD"):
            dst = current
        if dst.startswith("refs/heads/"):
            dst = dst[len("refs/heads/"):]
        out.append(dst)
    return out


# Quoted text, escapes, or a comment: # starts one only at the start of a word.
COMMENT = re.compile(r"""'[^']*'|"(?:\\.|[^"\\])*"|\\.|(?:(?<=[\s;&|()])|^)#.*""")


def split_tokens(line, operators="();<>|&"):
    """Words and operators. ValueError on an unbalanced quote. With a newline among the operators
    it reads a whole command, quotes spanning lines included."""
    lex = shlex.shlex(line, posix=True, punctuation_chars=operators)
    lex.whitespace = "".join(c for c in " \t\r\n" if c not in operators)
    lex.whitespace_split = True
    lex.commenters = ""  # shlex would also cut at a # inside a word, hiding the rest of the line
    return list(lex)


def split_line(line):
    """The simple commands on one line, as token lists. ValueError on an unbalanced quote."""
    out, seg = [], []
    for tok in split_tokens(line):
        if tok and set(tok) <= SEPARATORS:
            if seg:
                out.append(seg)
            seg = []
        else:
            seg.append(tok)
    return out + [seg] if seg else out


def uncomment(line):
    return COMMENT.sub(lambda m: "" if m.group(0).startswith("#") else m.group(0), line)


def command_lines(cmd):
    return cmd.replace("\\\n", " ").splitlines()


def segments(cmd):
    """The simple commands in cmd. ValueError when a line leaves a quote open: track-touched.py
    relies on that to mark every repo. The guard itself uses readings()."""
    return [seg for line in command_lines(cmd) for seg in split_line(uncomment(line))]


def readings(cmd):
    """Ways to read a command, each a list of simple commands; every one must pass. Normally one.
    A quote left open on a line (a multi-line commit message, an apostrophe in a comment) makes it
    unclear what is text, so the command is also read with all quotes dropped: a push after such a
    message is seen. The cost: a message line that itself reads `git push origin main` is blocked."""
    lines, unclear, first = command_lines(cmd), False, []
    bare = [split_line(re.sub(r"[\"'\\]", " ", line)) for line in lines]
    for line, plain in zip(lines, bare):
        try:
            split_line(line)
            first += split_line(uncomment(line))
        except ValueError:
            unclear = True
            first += plain
    return [first, [seg for plain in bare for seg in plain]] if unclear else [first]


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
        if seg[0] in KEYWORDS:
            seg = seg[1:]  # then git push
        elif "=" in seg[0] and not seg[0].startswith("-"):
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


def switch_merge(seg, fed, cmd, d):
    """With the merge switch on: why this merge still needs a person, or None. The switch doesn't
    cover protected branches other than the ship-base (main in a git-flow repo is production).
    Anything that leaves the PR or its base unclear is blocked."""
    pos, k = [], 1
    while k < len(seg):
        if seg[k] in GH_MERGE_VALUE_OPTS:
            k += 2
            continue
        if not seg[k].startswith("-"):
            pos.append(seg[k])
        k += 1
    if fed or len(pos) != 3 or re.search(r"[$`]", pos[2]) or re.search(r"\bpr\s+edit\b", cmd):
        return MERGE_UNCLEAR + "; run `gh pr merge <number>` on its own, with the PR number spelled out"
    named = named_repo(seg, {})
    try:
        # Must finish well inside this hook's timeout in hooks.json: a hook that times out doesn't block.
        p = subprocess.run(["gh", "pr", "view", pos[2], *(["-R", named] if named else []), "--json", "baseRefName",
                            "-q", ".baseRefName"], cwd=d, capture_output=True, text=True, timeout=10)
        base = p.stdout.strip() if p.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        base = ""
    if not base:
        return MERGE_UNCLEAR + ": GitHub didn't return its base branch"
    top, ship = git(d, "rev-parse", "--show-toplevel"), None
    try:
        with open(setup_path(top, "ship-base")) as fh:
            ship = next((l.strip() for l in fh if l.strip() and not l.strip().startswith("#")), None)
    except OSError:
        pass
    # As ship-pr: no ship-base means the default branch, unless the repo looks git-flow.
    if not ship and not any(git(d, "rev-parse", "-q", "--verify", f"refs/remotes/origin/{b}") for b in ("develop", "development")):
        ship = git(d, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD").split("/", 1)[-1]
    if base != ship and any(fnmatch.fnmatchcase(base, p) for p in protected(d)):
        return f"merges a pull request into protected branch '{base}', which the merge switch doesn't cover"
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


def hook_edit(tool_input, cwd, root):
    """Why this file edit can switch off the git pre-push hook, or None: the installed hook, the
    guard copy it loads, or core.hooksPath written into a git config file."""
    path = tool_input.get("file_path") or tool_input.get("notebook_path")
    if not path:
        return None
    path = os.path.join(cwd, os.path.expanduser(path))
    for p in (os.path.normpath(path), os.path.realpath(path)):
        low = p.lower()  # macOS file names ignore case
        hook = re.search(r"/\.git/(?:.*/)?hooks/(?:pre-push|agent-loop-)", low)
        config = re.search(r"/\.git/(?:.*/)?config(?:\.worktree)?$|/\.gitconfig$|/git/config$", low)
        if hook or (config and "hookspath" in json.dumps(tool_input).lower()):
            repo = p[:low.index("/.git/")] if "/.git/" in low else cwd
            if opted(repo) or workspace_opted(root) or workspace_opted(cwd):
                return f"{TAMPER} (edits {path})"
    return None


# Text that has to do with switching the pre-push hook off.
HOOK_WORDS = re.compile(r"core\.hookspath|hooks/(?:pre-push|agent-loop-push-guard)\b|install-git-hook\.sh|CLAUDECODE", re.I)
# Commands that can only read and print, whatever their options (sort, uniq, sed, rg, find and git
# are judged in reads()).
READERS = {"ls", "cat", "head", "tail", "grep", "egrep", "fgrep", "wc", "echo", "printf", "which", "type", "stat",
           "diff", "cmp", "jq", "cut", "tr", "true", "pwd", "test", "[", "[["}
OPERATOR = re.compile(r"<<<|<<|>>|>&|&>>|&>|>\||&&|\|\||\|&|[()|;&<>\n]")


def runs_hook(seg):
    """Runs a pre-push hook by hand (many repos keep their test run in .githooks/pre-push)."""
    if seg and seg[0] in SHELLS:
        seg = [a for k, a in enumerate(seg) if k and (a not in ("-n", "-x", "-e"))]
    return bool(seg) and re.fullmatch(r"[\w./~-]*hooks/pre-push", seg[0]) is not None


def reads(seg):
    """This simple command can only read and print, or records and describes work (git add and
    commit, gh pr and issue), or runs a hook. None of these can switch a hook or the switch."""
    while seg and seg[0] in KEYWORDS:
        seg = seg[1:]
    if not seg:
        return True
    name, args = seg[0], seg[1:]
    words = [a for a in args if not a.startswith("-")]
    if name in READERS or runs_hook(seg):
        return True
    if name == "gh":
        return gh_positionals(seg)[:1] in (["pr"], ["issue"], ["run"])
    if name == "rg":
        return not any(a.startswith("--pre") for a in args)
    if name == "sort":
        return not any(re.match(r"-\w*o|--o", a) for a in args)
    if name == "uniq":
        return not words  # its second argument is an output file
    if name == "sed":  # printing line ranges only: sed scripts can write files
        return "-n" in args and bool(words) and re.fullmatch(r"[\d,$;p ]+", words[0]) is not None \
            and all(a in ("-n", "-E") for a in args if a.startswith("-"))
    if name == "find":
        return not any(re.match(r"-(delete|exec|ok|fprint|fls)", a) for a in args)
    if name == "git":
        if args[:1] == ["-C"]:
            args = args[2:]
        if args[:1] == ["config"]:
            words = [a for a in args[1:] if not a.startswith("-")]
            flags = {a for a in args[1:] if a.startswith("-")}
            return len(words[1:] if words[:1] == ["get"] else words) <= 1 and flags <= {
                "--get", "--get-all", "--list", "-l", "--show-origin", "--show-scope", "--local", "--global",
                "--system", "--worktree"}
        if args[:1] in (["add"], ["commit"]):
            return True
        return bool(args) and args[0] in ("status", "log", "diff", "show", "rev-parse", "ls-files", "blame", "grep") \
            and not any(re.match(r"-O|--o", a) for a in args)
    return False


def only_reads(cmd, words):
    """Every part of cmd that mentions `words` (a regex) only reads and prints it. A part is a whole
    pipeline. False when unsure: heredocs, open quotes, substitutions, text written to a file or
    handed to a command that could act on it."""
    def new():
        return {"segs": [[]], "text": [], "ok": True, "files": []}
    pipes, pipe, depth, target = [], new(), 0, None
    lines = command_lines(cmd)
    try:
        try:
            for line in lines:
                split_tokens(line)
            lines = [uncomment(line) for line in lines]
        except ValueError:
            pass  # a quote spans lines, so a # may be text: leave comments in
        tokens = split_tokens("\n".join(lines) + "\n;", "();<>|&\n")
    except ValueError:
        return False
    for tok in tokens:
        if not (tok and set(tok) <= SEPARATORS | {"\n"}):
            # A mention inside a quote that spans lines may really be a command after a stray apostrophe.
            if "`" in tok or (words.search(tok) and ("$(" in tok or "\n" in tok)):
                return False
            pipe["text"].append(tok)
            if target:  # where a redirect goes
                if target != "<" and not (tok in ("/dev/null", "/dev/stdout", "/dev/stderr")
                                          or (target == ">&" and re.fullmatch(r"\d|-", tok))):
                    pipe["files"].append(tok)
                target = None
            else:
                pipe["segs"][-1].append(tok)
            if depth:  # what follows ")" can still read the group's output: ( ... ) | sh
                pipe["ok"] = False
            continue
        for op in OPERATOR.findall(tok):
            if op.startswith("<<"):
                return False
            if op[0] in "<>" or op.startswith("&>"):
                target = op
            elif op in ("|", "|&"):
                pipe["segs"].append([])
            else:
                depth = max(0, depth + (op == "(") - (op == ")"))
                pipes.append(pipe)
                pipe, target = new(), None
    for p in pipes:
        if p["files"] and not (runs_hook(p["segs"][0]) and not words.search(" ".join(p["files"]))):
            p["ok"] = False  # a hook's own output may go to a log
        if len(p["segs"]) > 1 and p["segs"][0][:1] in (["}"], ["done"], ["fi"], ["esac"]):
            return False  # a block's output goes somewhere: can't tell what it carries
        if words.search(" ".join(p["text"])) and not (p["ok"] and all(reads(x) for x in p["segs"])):
            return False
    return True


def literals(segs, cmd):
    """Variables whose value is plain in the command itself: set once, on its own, to fixed text
    (B=fix/x; git push origin $B), and not set in any other way."""
    found = {}
    for seg in segs:
        if all(re.match(r"[A-Za-z_]\w*=", a) for a in seg):
            for a in seg:
                name, value = a.split("=", 1)
                found.setdefault(name, []).append(value)
    return {n: v[0] for n, v in found.items()
            if len(v) == 1 and re.fullmatch(r"[\w./:@-]+", v[0])
            and len(re.findall(rf"(?<![$\w{{]){n}\b", cmd)) == 1 and not re.search(rf"\$\{{{n}:?=", cmd)}


def check(cmd, cwd, root=None):
    # Hook tampering is judged on the whole command, where agent-loop is in use (this repo, or a
    # workspace holding an opted-in repo). Pushes and merges below are judged per target repo.
    root = root or os.environ.get("CLAUDE_PROJECT_DIR") or cwd  # the session's folder
    # Pattern first: the workspace scan costs git calls per repo, so only pay it when needed.
    hit = HOOK_TAMPER.search(cmd) or HOOKS_OFF.search(cmd)
    if hit and not only_reads(cmd, HOOK_WORDS) and (workspace_opted(root) or workspace_opted(cwd)):
        return f"{TAMPER} (matched: {' '.join(hit.group(0).split())[:80]})"
    # GH_REPO set anywhere in the command (export GH_REPO=..; env GH_REPO=.. gh ..) counts.
    m = re.search(r"\bGH_REPO=['\"]?([^\s;&|'\"]+)", cmd)
    gh_repo = m.group(1) if m else None
    for segs in readings(cmd):
        d, fixed, known = cwd, literals(segs, cmd), {}
        for seg in segs:
            known.update((a.split("=", 1)[0], fixed[a.split("=", 1)[0]]) for a in seg if a.split("=", 1)[0] in fixed)
            seg = [re.sub(r"\$(?:\{(\w+)\}|(\w+))", lambda m: known.get(m.group(1) or m.group(2), m.group(0)), a) for a in seg]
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
                applies, path = gh_target(seg, env, d, root)
                if applies and not ALLOW_MERGE:
                    return "merges a pull request directly; ship with the ship-pr skill, which merges routine changes and hands risky ones to a human"
                if applies:
                    if "GH_REPO" in env and named_repo(seg, {}) is None:
                        seg = [*seg, "-R", env["GH_REPO"]]
                    reason = switch_merge(seg, fed, cmd, path)
                    if reason:
                        return reason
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
        # Only a person may turn the merge switch on: block any command that could, and any file edit that names it.
        # shortcut: also blocks editing agent-loop's own docs with the plugin on; spelling the name in
        # pieces gets past it, which only a hostile agent would do.
        # Reading it (echo "$NAME", grep NAME docs) is fine.
        text = tool_input.get("command") or json.dumps(tool_input)
        named = next((s for s in SWITCHES if s in text), None)
        if named and not (tool_input.get("command") and only_reads(text, re.compile("|".join(SWITCHES)))):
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
        reason = hook_edit(tool_input, cwd, os.environ.get("CLAUDE_PROJECT_DIR") or cwd) or check(cmd, cwd)
    except (ValueError, TypeError):
        return 0  # not a hook call this guard understands
    if reason and reason.startswith(TAMPER):
        print(f"agent-loop: blocked, this {reason}. Only a person may change that hook."
              + (" If you are only writing notes or docs that mention it, use the Edit or Write tool: shell text "
                 "can't be told apart from a command that runs." if cmd else ""), file=sys.stderr)
        return 2
    if reason and ALLOW_MERGE and reason.startswith("merges a pull request"):
        print(f"agent-loop: blocked, this {reason}. If the target is protected, give the person the command to run "
              "themselves: ! gh pr merge <number> -R <owner/repo>", file=sys.stderr)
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
