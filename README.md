# agent-loop

The team's high-trust coding loop, as one Claude Code plugin: **agent writes good code → agent verifies it → issues found → fixed**, with no human in the inner loop. Same plugin on every laptop, server and bot.

## What's inside

| Piece | Role in the loop |
|---|---|
| `hooks/verify-gate.sh` (Stop hook) | The agent can't finish while `<repo>/.claude/verify.sh` fails. Failures go back to the agent to fix. Max 3 retries per session, then it hands back to a human. Skips when nothing changed since the last pass. |
| `agents/verifier.md` | Read-only, fresh-eyes reviewer (Sonnet). Checks the change against the task, finds bugs, and catches weakened tests. |
| `skills/definition-of-done/` | The shared bar for "good code" and "done". |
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

## Knobs

- `AGENT_LOOP_SKIP=1`: disable the gate for one session.
- `AGENT_LOOP_MAX_RETRIES=5`: change the retry cap (default 3).
- State lives in `.git/agent-loop/` (never committed).

## Update everyone

Bump `version` in `.claude-plugin/plugin.json`, then push. Teammates get the update through `/plugin marketplace update agent-loop`, or automatically if auto-update is on.

## Test

```
bash tests/verify-gate.test.sh
```

## Measure trust, not volume

The number that matters is the **share of agent PRs merged with no human fix-up commits**, not the PR count. Track it per repo. Automate a repo's triggers only once it is consistently high.

## Next (only once the loop is trusted)

The factory: run the same plugin from GitHub Actions (`anthropics/claude-code-action`), n8n webhooks (`claude -p`) or `/schedule`, triggered by issues, Slack, Sentry or cron. Keep human approval on merge.
