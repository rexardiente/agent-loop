# agent-loop

The team's high-trust coding loop, as one Claude Code plugin: **agent writes good code → agent verifies it → issues found → fixed**, with no human in the inner loop. Same plugin on every laptop, server and bot.

## What's inside

| Piece | Role in the loop |
|---|---|
| `hooks/verify-gate.sh` (Stop hook) | The agent can't finish while `<repo>/.claude/verify.sh` fails. Failures go back to the agent to fix. Max 3 retries per session, then it hands back to a human. Skips when nothing changed since the last pass. |
| `agents/verifier.md` | Read-only, fresh-eyes reviewer (Sonnet). Checks the change against the task, finds bugs, and catches weakened tests. |
| `skills/definition-of-done/` | The shared bar for "good code" and "done". |
| `skills/ship-pr/` | The only way the agent ships. It opens the PR and **merges routine changes**. If the repo has its own CI, it **waits for CI to pass** before merging (failed or stuck CI → `needs-human`). Risky ones (schema, infra, `.claude/`, `.github/`, large diffs, missing or failing checks) get a `needs-human` label and wait for you. A hook blocks direct `gh pr merge`. |
| `hooks/run-limited.sh` | **Machine safety.** Every check run goes through it: only one run per machine at a time (parallel sessions queue), low CPU priority, worker and heap caps (`AGENT_LOOP_CPUS` = half the cores, `AGENT_LOOP_HEAP_MB` = a quarter of RAM, max 4 GB) for `verify.sh` to use. On Linux with systemd it adds hard caps of 50% CPU and 50% RAM. macOS has no per-process RAM cap, so there the worker and heap caps are what hold. |
| `agents/scout.md` | Cheap Haiku explorer for finding code. |
| `hooks/pkill-guard.py` | Blocks the macOS `pkill` pattern-flag footgun. |

## Install (each person or machine, once)

```
/plugin marketplace add rexardiente/agent-loop
/plugin install agent-loop@agent-loop
```

To try it from a local checkout, run `/plugin marketplace add ~/Development/agent-loop`.

## Turn it on in a repo

1. Copy `templates/verify.sh` to `<repo>/.claude/verify.sh`, edit the commands, then `chmod +x`. **No verify.sh means no gate.** Opting in per repo is deliberate.
2. Merge `templates/settings.json` into `<repo>/.claude/settings.json`. Anyone who clones the repo is then prompted to install the plugin.
3. Add `templates/CLAUDE.md` to the repo's CLAUDE.md.
4. Optional: copy `templates/risky-paths` to `<repo>/.claude/risky-paths` and edit it. Add `.claude/reviewers` (one GitHub login per line) to request reviews on risky PRs.

## Knobs

- `AGENT_LOOP_SKIP=1`: disable the gate for one session.
- `AGENT_LOOP_MAX_RETRIES=5`: change the retry cap (default 3).
- `AGENT_LOOP_MAX_FILES` / `AGENT_LOOP_MAX_LINES`: the size limits above which `ship-pr` hands a PR to a human (defaults 30 / 400).
- `AGENT_LOOP_CI_WAIT=1800`: seconds `ship-pr` waits for the repo's CI (0 = don't wait). `AGENT_LOOP_CI_GRACE=90`: how long it waits for checks to appear before treating the repo as having no CI. `AGENT_LOOP_CI_POLL=20`: seconds between polls.
- `AGENT_LOOP_CPUS`, `AGENT_LOOP_HEAP_MB`: override the resource caps.
- State lives in `.git/agent-loop/` (never committed).

## Update everyone

Bump `version` in `.claude-plugin/plugin.json`, then push. Teammates get the update through `/plugin marketplace update agent-loop`, or automatically if auto-update is on.

## Test

```
bash tests/verify-gate.test.sh
bash tests/ship-pr.test.sh
bash tests/run-limited.test.sh
bash tests/ship-pr-live.test.sh   # full ship path with a fake gh
```

## Measure trust, not volume

The number that matters is the **share of agent PRs merged with no human fix-up commits**, not the PR count. Track it per repo. Automate a repo's triggers only once it is consistently high.

## No server CI needed

The local gate is the trusted check, so this works on GitHub Free with no Actions minutes. GitHub Free doesn't enforce branch protection on private repos, so `ship-pr` makes the routine-or-risky decision locally. Its limit: a person who disables the plugin can still merge by hand.

## Next (only once the loop is trusted)

The factory: run the same plugin from GitHub Actions (`anthropics/claude-code-action`), n8n webhooks (`claude -p`) or `/schedule`, triggered by issues, Slack, Sentry or cron. Keep human approval on merge.
