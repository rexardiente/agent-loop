#!/usr/bin/env python3
"""git pre-push hook (installed by scripts/install-git-hook.sh): agents can't push to protected branches.

Git runs this for every push, however it was started (a script, an alias, xargs, Python), so it
covers what hooks/push-guard.py can't see in the command text. It applies only inside Claude Code
(CLAUDECODE=1); people pushing from their own terminal are not affected. Any pre-push hook that
was there before is kept as pre-push.local and still runs.

shortcut: `git push --no-verify`, `-c core.hooksPath=...` and clearing CLAUDECODE skip it; push-guard
blocks those spelled out in a command. Server-side branch protection is the only hard stop.
"""
import fnmatch, importlib.util, os, subprocess, sys
sys.dont_write_bytecode = True  # no __pycache__ next to the hook

here = os.path.dirname(os.path.abspath(__file__))
ZERO = "0" * 40


def chain(stdin_text):
    local = os.path.join(here, "pre-push.local")
    if not os.access(local, os.X_OK):
        return 0
    return subprocess.run([local, *sys.argv[1:]], input=stdin_text, text=True).returncode


def main():
    updates = sys.stdin.read()
    if os.environ.get("CLAUDECODE") == "1":
        path = os.path.join(here, "agent-loop-push-guard.py")  # installed copy
        if not os.path.exists(path):
            path = os.path.join(here, "push-guard.py")  # run straight from the plugin
        spec = importlib.util.spec_from_file_location("push_guard", path)
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        prot = guard.protected(os.getcwd())
        for line in updates.splitlines():
            parts = line.split()
            if len(parts) != 4 or not parts[2].startswith("refs/heads/"):
                continue
            branch = parts[2][len("refs/heads/"):]
            if any(fnmatch.fnmatchcase(branch, p) for p in prot):
                what = "delete" if parts[1].strip("0") == "" else "push to"
                print(f"agent-loop: agents may not {what} protected branch '{branch}'. "
                      "Push a feature branch and ship with the ship-pr skill.", file=sys.stderr)
                return 1
    return chain(updates)


if __name__ == "__main__":
    sys.exit(main())
