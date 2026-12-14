#!/usr/bin/env python3
"""How agent-loop has gone in one repo, as JSON on stdout: gate runs (local log) and agent PRs
(GitHub, read from ship-pr's "### agent-loop" block). Read-only.

Usage: history.py [repo] [--days N]   (default: current repo, 30 days)
"""
import glob
import json
import os
import re
import statistics
import subprocess
import sys
import time
from collections import Counter, defaultdict
from datetime import datetime, timezone

sys.dont_write_bytecode = True


def git(root, *args):
    r = subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def gate_runs(root, since):
    common = os.path.abspath(os.path.join(root, git(root, "rev-parse", "--git-common-dir")))
    # shortcut: a removed worktree takes its log with it; only live checkouts are counted.
    logs = [os.path.join(common, "agent-loop", "log")] + glob.glob(os.path.join(common, "worktrees", "*", "agent-loop", "log"))
    runs = []
    for path in logs:
        try:
            lines = open(path).read().splitlines()
        except OSError:
            continue
        for line in lines:
            p = line.split("\t")
            if len(p) >= 6 and p[0].isdigit() and int(p[0]) >= since:
                runs.append({"t": int(p[0]), "result": p[1], "secs": int(p[2] or 0), "session": p[3], "fp": p[4], "error": p[5]})
    return runs


def gate_summary(runs):
    if not runs:
        return {"runs": 0}
    res = Counter(r["result"] for r in runs)
    secs = sorted(r["secs"] for r in runs)
    by_fp = defaultdict(set)
    for r in runs:
        by_fp[r["fp"]].add("pass" if r["result"] == "pass" else "fail")
    sessions = defaultdict(list)
    for r in runs:
        sessions[r["session"]].append(r["result"])
    return {
        "runs": len(runs), "results": dict(res),
        "secs_median": statistics.median(secs), "secs_p90": secs[min(len(secs) - 1, int(.9 * len(secs)))],
        "sessions": len(sessions),
        "sessions_blocked": sum(1 for v in sessions.values() if any(x != "pass" for x in v)),
        "sessions_gave_up": sum(1 for v in sessions.values() if "exhausted" in v),
        # The same code both passed and failed: a flaky check, not the agent's bug.
        "flaky_fingerprints": sum(1 for v in by_fp.values() if v == {"pass", "fail"}),
        "top_errors": Counter(r["error"] for r in runs if r["result"] != "pass" and r["error"]).most_common(8),
    }


def reason_key(r):
    if m := re.match(r"touches \S+ \((.+)\)$", r):
        return "risky:" + m.group(1)
    if "lines changed" in r:
        return "size:lines"
    if "files changed" in r:
        return "size:files"
    if "verify.sh failed" in r:
        return "checks-failed"
    return r


def agent_prs(root, since):
    raw = subprocess.run(["gh", "pr", "list", "--state", "all", "-L", "40", "--json",
                          "number,state,createdAt,mergedAt,body,commits,url"], cwd=root, capture_output=True, text=True)
    if raw.returncode != 0:
        return None, raw.stderr.strip()[:200]
    out = []
    for pr in json.loads(raw.stdout or "[]"):
        body = pr.get("body") or ""
        if "### agent-loop" not in body:
            continue
        created = datetime.fromisoformat(pr["createdAt"].replace("Z", "+00:00"))
        if created.timestamp() < since:
            continue
        block = body[body.index("### agent-loop"):]
        decision = (re.search(r"Decision: \*\*(\S+)\*\*", block) or [None, "unknown"])[1]
        reasons = sorted({reason_key(r) for r in re.findall(r"^- Needs a human: (.+)$", block, re.M)})
        # Commits written after the PR opened: a person's fix-ups, or the agent's own follow-ups (same
        # identity, so not told apart). Author date, because ship-pr's rebase resets the commit date.
        later = sum(1 for c in pr.get("commits") or []
                    if datetime.fromisoformat((c.get("authoredDate") or c["committedDate"]).replace("Z", "+00:00")).timestamp()
                    > created.timestamp() + 60)
        out.append({"number": pr["number"], "url": pr["url"], "state": pr["state"], "decision": decision,
                    "reasons": reasons, "changed_after_opening": later})
    return out, None


def pr_summary(prs):
    merged = [p for p in prs if p["state"] == "MERGED"]
    unchanged = [p for p in merged if p["changed_after_opening"] == 0]
    reasons = Counter(r for p in prs for r in p["reasons"])
    # A reason whose PRs were all merged exactly as shipped may be guarding nothing.
    never_mattered = sorted(k for k in reasons
                            if all(p["state"] == "MERGED" and p["changed_after_opening"] == 0 for p in prs if k in p["reasons"]))
    return {
        "shipped": len(prs), "decisions": dict(Counter(p["decision"] for p in prs)),
        "merged": len(merged), "merged_as_shipped": len(unchanged),
        "trust_rate": round(len(unchanged) / len(merged), 2) if merged else None,
        "closed_unmerged": sum(1 for p in prs if p["state"] == "CLOSED"),
        "open": sum(1 for p in prs if p["state"] == "OPEN"),
        "needs_human_reasons": dict(reasons.most_common()),
        "reasons_always_merged_unchanged": never_mattered,
        "prs": prs,
    }


def main():
    args = sys.argv[1:]
    days = 30
    if "--days" in args:
        i = args.index("--days"); days = int(args[i + 1]); del args[i:i + 2]
    root = git(args[0] if args else ".", "rev-parse", "--show-toplevel")
    if not root:
        print("history: not inside a git repo", file=sys.stderr)
        return 1
    since = int(time.time()) - days * 86400
    prs, err = agent_prs(root, since)
    json.dump({"repo": root, "days": days, "gate": gate_summary(gate_runs(root, since)),
               "pull_requests": pr_summary(prs) if prs is not None else {"error": err}}, sys.stdout, indent=1)
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
