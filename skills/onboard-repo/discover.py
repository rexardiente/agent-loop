#!/usr/bin/env python3
"""Facts about a repo for onboarding to agent-loop, as JSON on stdout. Read-only.

Usage: discover.py [repo]   (default: the current repo)

It reports what is there; the onboard-repo skill decides what to do with it. Env files are
listed by name only, never read.
"""
import json
import os
import re
import subprocess
import sys
from collections import Counter

sys.dont_write_bytecode = True
SENSITIVE = re.compile(
    r"(^|/)(migrations?|prisma|schema|auth|authn|authz|identity|permissions?|security|crypto|"
    r"payments?|payswitch|billing|checkout|invoices?|wallets?|ledger|refunds?|webhooks?|tenants?|"
    r"deploy|deployment|infra|terraform|k8s|helm|docker)(/|$)", re.I)
HOTFIX = re.compile(r"\b(hotfix|revert|rollback|incident|urgent|prod(uction)? (fix|bug))\b", re.I)
TEST_FILE = re.compile(r"(\.(test|spec)\.[cm]?[jt]sx?$)|(^|/)test_[^/]+\.py$|_test\.(py|go)$")


def run(args, cwd, timeout=60):
    try:
        r = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        return r.stdout if r.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def load_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def first_line(path):
    try:
        with open(path) as f:
            return f.readline().strip()
    except OSError:
        return None


def package_info(root, files):
    pkg = load_json(os.path.join(root, "package.json"))
    if pkg is None:
        return None
    locks = {"pnpm-lock.yaml": "pnpm", "yarn.lock": "yarn", "package-lock.json": "npm", "bun.lockb": "bun", "bun.lock": "bun"}
    manager = next((m for f, m in locks.items() if os.path.exists(os.path.join(root, f))), None)
    if not manager and isinstance(pkg.get("packageManager"), str):
        manager = pkg["packageManager"].split("@")[0]
    deps = {**pkg.get("dependencies", {}), **pkg.get("devDependencies", {})}
    manifests = [f for f in files if f.endswith("package.json") and "node_modules/" not in f]
    for m in manifests:  # monorepo: runners declared in workspace packages count too
        sub = load_json(os.path.join(root, m)) or {}
        deps.update(sub.get("dependencies", {}) or {}); deps.update(sub.get("devDependencies", {}) or {})
    scripts = pkg.get("scripts", {}) or {}
    return {
        "manager": manager or "npm",
        "node": first_line(os.path.join(root, ".nvmrc")) or first_line(os.path.join(root, ".node-version"))
                or (pkg.get("engines") or {}).get("node"),
        "monorepo": [n for n, f in (("turbo", "turbo.json"), ("nx", "nx.json"), ("pnpm-workspaces", "pnpm-workspace.yaml"))
                     if os.path.exists(os.path.join(root, f))] + (["workspaces"] if pkg.get("workspaces") else []),
        "packages": len(manifests),
        "scripts": {k: v for k, v in scripts.items()
                    if re.search(r"lint|type|tsc|test|check|build|format|verify", k, re.I)},
        # A script that rewrites files (lint --fix, prettier --write) must not run in verify.sh.
        "mutating_scripts": sorted(k for k, v in scripts.items() if re.search(r"--fix\b|--write\b|\s-w\b", str(v))),
        "test_runners": sorted(r for r in ("vitest", "jest", "mocha", "ava", "@playwright/test", "cypress") if r in deps),
        "typescript": "typescript" in deps,
        "eslint": any(d == "eslint" or d.startswith("@eslint/") for d in deps),
        "codegen": sorted(c for c, d in (("prisma", "prisma"), ("graphql-codegen", "@graphql-codegen/cli")) if d in deps),
    }


def ci_commands(root):
    out = []
    wf = os.path.join(root, ".github", "workflows")
    for name in sorted(os.listdir(wf)) if os.path.isdir(wf) else []:
        try:
            text = open(os.path.join(wf, name)).read()
        except OSError:
            continue
        runs = [m.strip() for m in re.findall(r"^\s*(?:-\s*)?run:\s*(.+)$", text, re.M) if m.strip() not in ("|", ">")]
        out.append({"file": name, "on_push_to_default": bool(re.search(r"push:[\s\S]{0,120}branches:[\s\S]{0,60}\b(main|master)\b", text)),
                    "deploys": bool(re.search(r"deploy|railway|fly |vercel|docker push|ghcr\.io|kubectl|helm ", text, re.I)),
                    "run": runs[:15]})
    return out


def pr_sizes(root):
    raw = run(["gh", "pr", "list", "--state", "merged", "-L", "40", "--json", "changedFiles,additions,deletions"], root)
    rows = json.loads(raw) if raw.strip() else []
    if not rows:
        return None
    files = sorted(r["changedFiles"] for r in rows)
    lines = sorted(r["additions"] + r["deletions"] for r in rows)
    pick = lambda xs, q: xs[min(len(xs) - 1, int(q * len(xs)))]
    return {"prs": len(rows), "files_median": pick(files, .5), "files_p80": pick(files, .8),
            "lines_median": pick(lines, .5), "lines_p80": pick(lines, .8)}


def docs_chain(root):
    found, d = [], os.path.abspath(root)
    home = os.path.expanduser("~")
    while True:
        for n in ("CLAUDE.md", "AGENTS.md", ".memory/INDEX.md", ".memory/MEMORY.md"):
            if os.path.isfile(os.path.join(d, n)):
                found.append(os.path.join(d, n))
        if d in (home, "/") or os.path.dirname(d) == d:
            return found
        d = os.path.dirname(d)


def main():
    root = run(["git", "rev-parse", "--show-toplevel"], sys.argv[1] if len(sys.argv) > 1 else ".").strip()
    if not root:
        print("discover: not inside a git repo", file=sys.stderr)
        return 1
    files = run(["git", "ls-files"], root).splitlines()
    head = run(["git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], root).strip()
    sens = Counter()
    for f in files:
        m = SENSITIVE.search(os.path.dirname(f) + "/")
        if m:
            sens[f[:m.end()].rstrip("/")] += 1
    hot = Counter()
    log = run(["git", "log", "-300", "--name-only", "--format=@@%s"], root)
    is_hot = False
    for line in log.splitlines():
        if line.startswith("@@"):
            is_hot = bool(HOTFIX.search(line))
        elif is_hot and line:
            hot[line] += 1
    existing = [p for p in (".claude/verify.sh", ".claude/risky-paths", ".claude/worktree-setup.sh", ".claude/settings.json",
                            ".claude/size-limits", ".claude/ship-base", ".claude/protected-branches")
                if os.path.exists(os.path.join(root, p))]
    facts = {
        "root": root,
        "default_branch": head.split("/", 1)[1] if "/" in head else None,
        "branches": sorted(b.strip().replace("origin/", "") for b in run(["git", "branch", "-r"], root).splitlines()
                           if "->" not in b and re.search(r"origin/(main|master|develop|development|staging)$", b.strip())),
        "files": len(files),
        "test_files": sum(1 for f in files if TEST_FILE.search(f)),
        "node": package_info(root, files),
        "python": any(os.path.exists(os.path.join(root, f)) for f in ("pyproject.toml", "setup.py", "requirements.txt")),
        "go": os.path.exists(os.path.join(root, "go.mod")),
        "env_files": sorted(f for f in os.listdir(root) if f.startswith(".env")),  # names only
        "ci": ci_commands(root),
        "deploy_files": sorted(f for f in files if re.search(r"(^|/)(Dockerfile|docker-compose[^/]*|railway\.json|fly\.toml|vercel\.json|Procfile)$", f))[:20],
        "sensitive_dirs": dict(sens.most_common(30)),
        "hotfix_files": dict(hot.most_common(15)),
        "pr_sizes": pr_sizes(root),
        "docs": docs_chain(root),
        "agent_loop_files": existing,
        # .claude/ git-ignored: the setup can't go in a PR as is (commit it, or keep it local).
        "claude_dir_ignored": subprocess.run(["git", "-C", root, "check-ignore", "-q", "--no-index", ".claude/verify.sh"]).returncode == 0,
    }
    json.dump(facts, sys.stdout, indent=1)
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
