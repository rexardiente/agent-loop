---
name: tune-repo
description: Review how agent-loop has worked in a repo (gate runs, agent PRs, fix-ups) and suggest changes to that repo's setup. Use when asked to tune agent-loop for a repo, or how the agent loop is doing there.
---

# Tune a repo's agent-loop setup

You read how the loop has actually gone in one repo, then suggest changes to that repo's own `.claude/` setup. Base every suggestion on the numbers.

## 1. Gather

```bash
python3 "${CLAUDE_SKILL_DIR}/history.py" <repo> --days 30
python3 "${CLAUDE_SKILL_DIR}/../onboard-repo/discover.py" <repo>
bash "${CLAUDE_SKILL_DIR}/../onboard-repo/prove.sh" --globs-only <repo>
```

`history.py` returns two sets of numbers.

**Gate runs** come from this checkout's local log: passes, failures, retries used up, run times, top errors, and flaky runs (the same code both passed and failed). Runs on other machines aren't included.

**Agent PRs** come from GitHub, read from ship-pr's `### agent-loop` block in each PR:
- the decisions and the reasons a PR needed a person
- PRs that were changed after opening, which are the fix-ups. The agent's own follow-up commits count here too, because the agent and the person usually commit under the same identity. Read the commits before blaming the agent.
- **trust_rate**: the share of merged agent PRs that merged exactly as shipped. This is the number that matters.

## 2. Judge

| Signal | Likely change |
|---|---|
| Flaky runs, or one test keeps failing in top errors | Fix the test, or quarantine it in `verify.sh` with a comment. Never just raise the retry cap. |
| Median check time over 2–3 minutes | Related tests only, cache builds, move slow suites to CI. |
| Sessions giving up often on the same error | A setup or environment problem (worktree setup, env file, Node version), not the agent's code. |
| A size reason on PRs that all merged unchanged | Raise `.claude/size-limits`. |
| A risky path that keeps firing and always merged unchanged | Consider narrowing it. **Never** for migrations, auth, money, tenants, deploy, or anything a hard rule names. |
| A risky path from the proof that matches no files | Fix the typo, or remove it if stale. |
| Low trust_rate | Read the changed-after-opening PRs. What did people fix? Add that to `verify.sh`, the docs or the risky paths. |
| Observe mode (`**`), with trust_rate high over 10+ PRs | Suggest moving to routine auto-merge. |

Never suggest relaxing the always-risky paths (`.claude/**`, `.github/**`, `CODEOWNERS`, `.env*`). They protect the safeguards themselves.

With fewer than about 5 agent PRs or 20 gate runs, say there isn't enough data yet. Suggest only fixes for clear problems.

## 3. Report, then change on request

Lead with the trust rate and the two or three changes that matter most, each with its evidence. Make no change until the person agrees. A registered local-only setup can only be changed in a session the person started with `AGENT_LOOP_ALLOW_SETUP=1`; if they haven't, say so. Then edit the repo's `.claude/` files on a branch, rerun `prove.sh` with fresh probes, and ship with `ship-pr`.

## Problems in agent-loop itself

Some findings are the plugin's fault, not the repo's. For example: the gate blocks for work that isn't the session's, `ship-pr` stops without a decision, or a guard blocks a harmless command. List these separately as plugin issues, written so they contain no repo names, code or business details.

Report the most important one with the `send-feedback` skill, and list the rest for the person. Never post to the public agent-loop repo yourself: this report comes from private repos.
