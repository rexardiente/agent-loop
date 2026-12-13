#!/usr/bin/env python3
"""PreToolUse(Bash) guard: block BSD pkill/pgrep with anything after the pattern.

macOS pkill stops option parsing at the first pattern, so `pkill -f "x" -n -U 501`
kills everything matching "-n", "-U" or "501" too (incl. every VS Code helper).
Exit 2 = block, message on stderr goes back to Claude.
"""
import json, os, shlex, sys

SEP = set(";&|()<>")
VALUE_OPTS = {"-F", "-G", "-g", "-J", "-L", "-P", "-s", "-t", "-U", "-u"}  # take the next token


def bad_segments(cmd):
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    toks = list(lex)
    out = []
    for i, t in enumerate(toks):
        if os.path.basename(t) not in ("pkill", "pgrep"):
            continue
        args = []
        rest = toks[i + 1:]
        for j, a in enumerate(rest):
            if a and set(a) <= SEP:
                break
            if a.isdigit() and j + 1 < len(rest) and rest[j + 1][:1] in "<>":
                break  # fd number of a redirect like 2>/dev/null
            args.append(a)
        positional = 0
        skip = False
        for a in args:
            if skip:
                skip = False
                continue
            if not positional and a in VALUE_OPTS:
                skip = True
                continue
            if positional and a.startswith("-"):
                out.append(" ".join([t] + args))
                break
            if not a.startswith("-"):
                positional += 1
                if positional > 1:  # second pattern, e.g. from $(id -u)
                    out.append(" ".join([t] + args))
                    break
    return out


def main():
    try:
        cmd = json.load(sys.stdin).get("tool_input", {}).get("command", "")
        hits = bad_segments(cmd)
    except Exception:
        return 0  # unparseable: don't get in the way
    if hits:
        sys.stderr.write(
            "BLOCKED: macOS pkill/pgrep treat everything after the first pattern as MORE "
            "patterns (this has killed all VS Code windows). Offending: " + hits[0] + "\n"
            "Put every option BEFORE a single pattern, e.g. `pkill -n -f 'apps/api/dist/main'`, "
            "or kill by port: `lsof -ti tcp:PORT -sTCP:LISTEN | xargs kill`. "
            "Dry-run with `pgrep -fl 'pattern'` first.\n"
        )
        return 2
    return 0


if __name__ == "__main__" and sys.argv[1:] == ["--test"]:
    block = [
        'pkill -f "apps/api/dist/main" -U $(id -u) --signal TERM -n',
        'pkill -f "node dist/main" -n 2>/dev/null; sleep 1',
        'cd x && pkill -f "apps/api/dist/main.js" -U $(id -u) ; sleep 1',
        'pgrep -fl "a" b',
    ]
    allow = [
        "pkill -n -f 'apps/api/dist/main'",
        'pkill -f "capture.mjs" ; pkill -f "live/ringa?key=abc"; pnpm build',
        'pkill -TERM -U 501 -f "x" 2>/dev/null || true',
        'pgrep -fl "x" | wc -l',
        'grep -E "pkill|killall" file',
        "ls -la",
    ]
    for c in block:
        assert bad_segments(c), c
    for c in allow:
        assert not bad_segments(c), c
    print("ok")
elif __name__ == "__main__":
    sys.exit(main())
