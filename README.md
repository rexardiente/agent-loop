# agent-loop

The team's high-trust coding loop, as one Claude Code plugin: **agent writes good code → agent verifies it → issues found → fixed**, with no human in the inner loop. Same plugin on every laptop, server and bot.

## What's inside

| Piece | Role in the loop |
|---|---|
| `hooks/verify-gate.sh` (Stop hook) | The agent can't finish while `<repo>/.claude/verify.sh` fails. Failures go back to the agent to fix. Max 3 retries per session, then it hands back to a human. Skips when nothing changed since the last pass. |
| `agents/verifier.md` | Read-only, fresh-eyes reviewer (Sonnet). Checks the change against the task **and against your hard rules**: the `CLAUDE.md`/`AGENTS.md` files from the repo up through the workspace, plus the rule entries that `.memory/INDEX.md` points to. It finds bugs and catches weakened tests. A broken rule is a FAIL even when every check passes, and the report names the rule and its file. It reads memory selectively and never copies confidential facts into its report. |
| `skills/onboard-repo/` | Sets a repo up: reads the stack, CI, docs and PR history, asks only what it can't tell, writes `.claude/`, then **proves** it in a throwaway worktree (checks pass, change no files, and catch planted errors; risky paths match real files) and ships it as a `needs-human` PR. Say *"onboard this repo to agent-loop"*. |
| `skills/tune-repo/` | After a few weeks: reads the gate log and the agent PRs on GitHub (trust rate, fix-ups, flaky checks, which `needs-human` reasons ever mattered) and suggests changes to that repo's setup. Say *"tune agent-loop for this repo"*. |
| `skills/send-feedback/` | When agent-loop itself misbehaves or doesn't support a stack, the agent reports it: to your private inbox if you set one up, otherwise as a draft for you to post. See **Feedback** below. |
| `skills/definition-of-done/` | The shared bar for "good code" and "done". |
| `skills/ship-pr/` | The only way the agent ships. It opens the PR and **merges routine changes**. If the repo has its own CI, it **waits for CI to pass** before merging (failed or stuck CI → `needs-human`). Risky ones (schema, infra, `.claude/`, `.github/`, large diffs, missing or failing checks) get a `needs-human` label and wait for you. A hook blocks direct `gh pr merge`. |
| `hooks/run-limited.sh` | **Machine safety.** Every check run goes through it: only one run per machine at a time (parallel sessions queue), low CPU priority, worker and heap caps (`AGENT_LOOP_CPUS` = half the cores, `AGENT_LOOP_HEAP_MB` = a quarter of RAM, max 4 GB) for `verify.sh` to use. On Linux with systemd it adds hard caps of 50% CPU and 50% RAM. macOS has no per-process RAM cap, so there the worker and heap caps are what hold. |
| `agents/scout.md` | Cheap Haiku explorer for finding code. |
| `hooks/push-guard.py` | Blocks a direct `git push` to a protected branch (main, master, the default branch, `.claude/ship-base` and anything in `.claude/protected-branches`), and file edits that would switch off the git `pre-push` hook. Also catches pushes behind `bash -c`, `eval` and wrappers (`env`, `sudo`, `timeout`, `xargs`…), pushes whose target is only known at run time (`$VAR`, `$(...)`, `xargs`), and `gh api` writes that change branches without a push: ref updates to a protected branch, plus the merges endpoint, contents commits and merge/commit GraphQL mutations for **any** branch (agents have no reason to use them). Known gap: a push in a script file or alias, or a GraphQL mutation read from a file. Agents push feature branches and ship through `ship-pr`. |
| `hooks/git-pre-push.py` | Optional git `pre-push` hook (`scripts/install-git-hook.sh`). Git runs it for every push however it was started (scripts, aliases, `xargs`, Python), so it covers what the command-text guard can't see. Acts only inside Claude Code (`CLAUDECODE=1`); your own terminal pushes are untouched. |
| `hooks/session-baseline.sh`, `hooks/track-touched.py` | Session scoping for the gate. At session start, it records each opted-in repo's state. On each edit or Bash command, it records which repos the session touched. The gate then holds a session only to its own changes. |
| `hooks/rebaseline.py` | **Reviews.** When a command moves a repo onto someone else's work (`git checkout`/`switch`, `gh pr checkout`, `git pull`, `git worktree add`), that becomes the session's new starting point. A reviewer isn't told to "fix the cause" of a teammate's failing PR. It only applies when the tree is clean, the new commit is on the remote, and none of the commits in the jump were made by you during this session, so the agent stays held to its own work. |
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
4. Copy `templates/ship-base` to `<repo>/.claude/ship-base` and set the branch agents may merge into. See **Branching models** below.
5. Recommended: run `bash <plugin>/scripts/install-git-hook.sh` in each clone (per machine; git hooks aren't committed). It uses git's real hooks dir (respects `core.hooksPath` and worktrees) and keeps any existing `pre-push` hook as `pre-push.local`, which still runs. It refuses when the hooks dir is inside the repo (husky's `.husky/` or a committed `core.hooksPath`), since that would change tracked files; there, add `python3 <plugin>/hooks/git-pre-push.py "$@"` to your own `pre-push` hook instead. The installed hook uses a copy of `push-guard.py`, so **rerun the installer after a plugin update**. Remove with `--uninstall` (agents can't: the guard blocks it).
6. Optional: copy `templates/risky-paths` to `<repo>/.claude/risky-paths` and edit it. Add `.claude/reviewers` (one GitHub login per line) to request reviews on risky PRs.

Requires git 2.31+ (`install-git-hook.sh` uses `--path-format`; `ship-pr` re-ships with `--force-with-lease --force-if-includes`, so it can't wipe fix-up commits someone pushed to the PR branch).

## Multi-repo workspaces

A workspace is a folder holding several repos, cloned there or symlinked in. The workspace root may itself be a repo (e.g. one that commits symlinks to other repos). Open Claude Code at the workspace root and the plugin covers every repo in it. **Each repo opts in on its own**: only repos with `.claude/verify.sh` get the gate, the guards and auto-merge. Others are left alone.

1. Enable the plugin once at the workspace root: merge `templates/settings.json` into `<workspace>/.claude/settings.json`. If the root isn't a repo, that file lives on your machine only, so each teammate adds it.
2. Opt a repo in: add `.claude/verify.sh` (and optionally `risky-paths`, `ship-base`) to that repo, as in "Turn it on in a repo" above.
3. Install the git hook in every opted-in repo: `bash <plugin>/scripts/install-git-hook.sh --workspace <workspace>`. Rerun it after plugin updates.
4. Add `templates/workspace-CLAUDE.md` to the workspace's `CLAUDE.md`.

What happens in a workspace session:
- **Check gate:** on stop, it runs `verify.sh` in every opted-in repo (the root's own repo plus each independent repo one level down) that **this session touched** and that changed since its last pass and since this session started. Work already sitting in a repo when the session opened, and changes another session makes in the same workspace, aren't held against this one. A repo counts as touched once the session edits a file in it (Edit/Write) or runs a command that may write there (its folder, `cd`, `git -C`, or a path argument). Read-only commands like `git status`, `ls` and `grep` don't count. If the session has no start snapshot (the plugin was enabled mid-session), every changed repo is checked. **The repo the session was opened in is always checked**, so single-repo sessions don't depend on tracking. Repos the session touches **outside** the workspace (a worktree elsewhere) are checked too. Subagents' edits count toward their parent session. Failures are reported by repo name (the link name for symlinked repos).
- **Guards:** a push is judged by its target repo (`cd <repo> && …`, `git -C <repo> …`). A `gh` command is judged by the repo it names (`-R`, `GH_REPO`, a PR URL, `repos/OWNER/NAME/` in an API path), matched against the origin remotes of the workspace's opted-in repos. A name only known at run time (`-R $REPO`) is blocked. A `gh` command that names no repo is judged by the folder it runs in. Repos that haven't opted in aren't blocked.
- **Opt-in can't be switched off by the agent:** a repo counts as opted in while `.claude/verify.sh` exists in any mode, or while it's on the remote default branch. Deleting it or `chmod -x` doesn't lift the guards.
- **Hook tampering** (`core.hooksPath`, `.git/hooks/pre-push`, `CLAUDECODE`) is blocked anywhere in a session whose workspace holds an opted-in repo.
- **`ship-pr`:** run it from inside the repo you changed, once per repo.

Limits:
- Repo discovery only looks one level down. Deeper repos are covered only once the session touches them.
- Two sessions in the **same checkout** still block each other. Use a worktree per session (see **Parallel sessions** below).
- Writes the command text doesn't show aren't tracked: a script that edits another repo, or MCP tools. A command the tracker can't parse fails closed, marking every opted-in repo the session covers.
- If one stop checks several changed repos, their checks run one after another.
- A reviewer who **edits** a teammate's branch that already fails is held to the whole branch's checks. The gate can't tell which failure is whose.

## Parallel sessions: one worktree each

Two sessions in the **same checkout** see each other's half-done changes and can block each other's checks. Give each task its own checkout instead. Claude Code does this with `cd <repo> && claude -w <task-name>`, which starts the session in a git worktree under `<repo>/.claude/worktrees/` on its own branch. Verified with real sessions: a worktree session isn't blocked by another session's broken file in the main checkout, and its own failures are reported by worktree name.

**Start worktree sessions from inside the repo, not the workspace root.** `claude -w` needs a git repo: at a workspace root that isn't one, it refuses. At a workspace root that *is* a repo (with repos linked inside), it isolates only the root repo, and the linked repos stay shared. Workspace-root sessions get neither the isolation nor the warning.

agent-loop supports that:
- `.claude/worktrees/` is added to the repo's local exclude file, so it never shows in `git status` of the main checkout. No commit is needed.
- **`.claude/worktree-setup.sh`** (optional, per repo; see `templates/worktree-setup.sh`) runs once in each new worktree before its first check, with `AGENT_LOOP_MAIN_CHECKOUT` set, for example to install dependencies and copy `.env`. If it fails, the gate blocks with a clear message.
- **`ship-pr` rebases onto the latest base** before checking and shipping, so checks and CI test what will actually merge. A conflict means `needs-human`, and the branch is left as it was.
- `ship-pr` merges from inside a worktree without touching the main checkout.
- A session that starts in a checkout where another session was active in the last 30 minutes **gets a warning** to use `claude -w`.

Tools that scan from the repo root (a root `eslint .`, a broad `tsconfig` include, vitest's default globs) can see `.claude/worktrees/`. Add it to their ignore settings. Per-package tooling isn't affected.

Not solved by worktrees: two tasks editing the same lines still conflict at merge time (you resolve it), and dev servers or databases on fixed ports need different ports per session.

## Branching models

`ship-pr` only auto-merges into the branch named in `.claude/ship-base`. Everything else gets a PR with the `needs-human` label.

| Your setup | `.claude/ship-base` | What happens |
|---|---|---|
| Trunk-based (PRs into `main`, deploy from `main`) | `main` | Routine PRs merge into `main`. |
| Git-flow (PRs into `development`, release by merging to `main`) | `development` | Routine PRs merge into `development`. The default branch (`main`) is protected automatically: PRs into it, and pushes to it, need a human. |
| Several long-lived branches (`release/*`, `production`, `staging`) | your integration branch | List the others, globs allowed, in `.claude/protected-branches`. When that file exists it replaces the automatic default-branch protection, so list the default branch there too. |

With no `.claude/ship-base`, the base is the repo's default branch. If the remote also has a `develop` or `development` branch, every PR is `needs-human` until you declare one. This stops a git-flow repo from auto-merging into its release branch by accident.

`.claude/` is always risky, so an agent can't change its own target or protections without a human.

Hosts: GitHub only (`gh`). Other git hosts are out of scope.

## Knobs

- `AGENT_LOOP_SKIP=1`: disable the gate for one session.
- `AGENT_LOOP_ALLOW_SETUP=1 claude`: let the agent change a **local-only** setup (a repo whose `.gitignore` keeps `.claude/` out of git, registered by the onboard-repo skill). Without it, agents can't edit, delete or `git clean -X` those files. Set it like `AGENT_LOOP_ALLOW_MERGE`.
- `AGENT_LOOP_ALLOW_MERGE=1 claude`: let the agent merge PRs in that one session, `needs-human` ones included, when you tell it to (the skills tell the agent to wait for your word; the guard then allows merges, except into a protected branch that isn't the `ship-base`, such as `main` in a git-flow repo: a person runs those). Set it only when starting Claude yourself: the guard blocks any agent command or edit that mentions it. Pushes to protected branches stay blocked. In VS Code there is no launch command, so add `"env": {"AGENT_LOOP_ALLOW_MERGE": "1"}` to the folder's `.claude/settings.local.json` yourself, and restart the session: it then stays on for every session in that folder until you remove it.
- `AGENT_LOOP_MAX_RETRIES=5`: change the retry cap (default 3).
- `AGENT_LOOP_MAX_FILES` / `AGENT_LOOP_MAX_LINES`: the size limits above which `ship-pr` hands a PR to a human. Per repo: `.claude/size-limits` with `files=N` and `lines=N` lines; the env wins; defaults 30 / 400.
- `AGENT_LOOP_CI_WAIT=1800`: seconds `ship-pr` waits for the repo's CI (0 = don't wait). `AGENT_LOOP_CI_GRACE=90`: how long it always gives checks to appear before it decides, because GitHub lists them one by one. With none by then, the repo counts as having no CI. `AGENT_LOOP_CI_POLL=20`: seconds between polls.
- `AGENT_LOOP_MERGE_METHOD=squash`: `squash`, `merge` or `rebase`, to match what the repo allows. If GitHub refuses the merge (method not allowed, required reviews, merge queue), the PR gets `needs-human` instead.
- `AGENT_LOOP_CPUS`, `AGENT_LOOP_HEAP_MB`: override the resource caps.
- State lives in `.git/agent-loop/` (never committed).

## Feedback

Agents report problems in agent-loop itself with the `send-feedback` skill, at most once per session. The gate suggests it on the last failed attempt, and `ship-pr` when it stops on an unexplained error.

- **With a private inbox**, reports are filed automatically. Set it once per machine: `git config --global agent-loop.feedbackRepo OWNER/NAME`. The repo must be private and the active `gh` account needs access to it.
- **Without one**, or if it can't be reached, nothing is sent. The agent shows a draft and the command to post it yourself.

Common secret formats, emails and home folder names are stripped, but names and business details can't be detected reliably, so read a draft before posting it publicly.

For maintainers: move useful reports to the public repo in cleaned-up form, and label the ones you want built `accepted`. Agents should only work on issues with that label, since anyone can write instructions into a public issue.

## Update everyone

Bump `version` in `.claude-plugin/plugin.json`, then push. Teammates get the update through `/plugin marketplace update agent-loop`, or automatically if auto-update is on.

## Test

```
bash tests/verify-gate.test.sh
bash tests/ship-pr.test.sh
bash tests/run-limited.test.sh
bash tests/ship-pr-live.test.sh   # full ship path with a fake gh
bash tests/push-guard.test.sh
bash tests/git-pre-push.test.sh
bash tests/track-touched.test.sh
bash tests/worktree.test.sh
bash tests/review.test.sh
bash tests/feedback.test.sh
```

## Measure trust, not volume

The number that matters is the **share of agent PRs merged with no human fix-up commits**, not the PR count. Track it per repo. Automate a repo's triggers only once it is consistently high.

## No server CI needed

The local gate is the trusted check, so this works on GitHub Free with no Actions minutes. GitHub Free doesn't enforce branch protection on private repos, so `ship-pr` makes the routine-or-risky decision locally. Its limit: a person who disables the plugin can still merge by hand.

## Next (only once the loop is trusted)

The factory: run the same plugin from GitHub Actions (`anthropics/claude-code-action`), n8n webhooks (`claude -p`) or `/schedule`, triggered by issues, Slack, Sentry or cron. Keep human approval on merge.
