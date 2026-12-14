---
name: onboard-repo
description: Set up a repo for agent-loop and prove the setup works, then ship it as a PR for a person to review. Use when asked to onboard a repo (or several repos in a workspace) to agent-loop, or to check an existing agent-loop setup.
---

# Onboard a repo to agent-loop

You set up a repo's `.claude/` so the agent loop works there: checks the gate runs, risky paths, size limits and worktree setup. You decide what you can from the repo, ask the person only what you can't, and **prove** the setup before shipping it. The proof is the point: a setup that is written but untested is not done.

Work on one repo at a time. For "onboard X and Y", do each fully, one PR each.

## 1. Discover

```bash
python3 "${CLAUDE_SKILL_DIR}/discover.py" <repo>
```

It prints facts as JSON: stack and scripts, scripts that rewrite files, test runners and test count, codegen, env file names, CI commands and whether CI deploys, sensitive folders, files touched by hotfix or revert commits, the size of recent merged PRs, the docs chain and any agent-loop files already there.

If `agent_loop_files` is not empty, the repo is already onboarded. Review it instead: run the proof (step 5) on what is there, and report what you would change and why. Write nothing unless the person asks.

## 2. Understand

- Read every file in `docs` (the CLAUDE.md / AGENTS.md chain, and the `.memory` index). Pick out hard rules that name code: "never edit X", money, tenants, auth, migrations, deploy. Open a `.memory` topic file only if its index line is about code paths.
- Read the CI `run` commands. Your checks should be the fast part of what CI already runs.
- Look at `sensitive_dirs` and `hotfix_files`: code that keeps needing urgent fixes is risky code.

**Never copy `.memory` text, or confidential facts from any doc, into a file you commit or into the PR.** Cite the rule by file path and heading only.

## 3. Ask only the real decisions

Use one AskUserQuestion prompt with at most three questions. Always ask:

- **Mode.** *Observe*: every agent PR waits for a person. *Routine auto-merge*: small, safe PRs merge once checks and CI pass. Recommend observe when CI deploys on merge, or the repo handles money, tenants or auth, or it is the repo's first time with agent-loop.

- **Where the setup lives**, only if `claude_dir_ignored` is true. The repo's `.gitignore` keeps `.claude/` out of git. Either:
  - *Committed*: un-ignore the agent-loop files in `.gitignore` and ship them in a PR. Teammates get them, and GitHub's copy keeps the guards on.
  - *Local only*: the setup stays on this machine and never goes in a PR. Worktrees use the main checkout's copy. Once registered, only a person can change it.

  Ask this even if the person has kept such files out of repos before. It is their call per repo.

Ask anything else only if the repo can't tell you, for example whether a merge deploys when neither CI nor the docs say. Decide everything else yourself and show it in the report.

## 4. Write the setup

Templates are in `${CLAUDE_SKILL_DIR}/../../templates`. Write into the repo's own `.claude/`:

- **`verify.sh`**: lint, typecheck and unit tests, the fast part of CI.
  - It runs from the folder being checked, which may be a worktree using the main checkout's copy of this script. Work from the current folder (`cd "$(git rev-parse --show-toplevel)"` is fine). Never locate the repo from the script's own path (`$0`, `dirname`, `BASH_SOURCE`). The same goes for `worktree-setup.sh`.
  - Never call a script listed in `mutating_scripts`. Run the non-writing form: `eslint` without `--fix`, `prettier --check`.
  - Pin the Node version through nvm if `node.node` is set.
  - Use `AGENT_LOOP_CPUS` and `AGENT_LOOP_HEAP_MB` (see the template).
  - If the full test suite is slow (hundreds of test files, or CI shows long test jobs), run only the tests related to this branch's changes. Compare against the merge-base with the base branch, not uncommitted changes: the agent commits before it stops. `jest --changedSince="$base"`, `vitest run --changed "$base"`.
- **`risky-paths`**. Include:
  - the template defaults that exist in this repo
  - the sensitive folders, hotfix hot spots and paths named by hard rules
  - deploy files, lockfiles and manifests
  - **the files that configure the checks**: lint, typecheck and test-runner configs, `tsconfig*`, `turbo.json`, shared config packages. Changing one can weaken the gate, so it must never auto-merge.
  - **code that runs with special power**: app entry points and bootstrap (`main.ts`, app or env config), audit logging, CLIs and admin scripts, debug endpoints. Open the entry points to find these; folder names alone miss them.

  In observe mode, put `**` first with a comment saying that removing it allows routine merges.
- **`size-limits`**, from `pr_sizes`: `files=` the p80, at least 30 and at most 100; `lines=` the p80, at least 400 and at most 1500. Without PR history, leave the file out (the defaults are 30 and 400). The p80 comes mostly from people's PRs. Any limit above 30 or 400 lets bigger agent PRs merge without review, so list it under "Decided" as a loosening of review.
- **`worktree-setup.sh`**: install dependencies with the lockfile frozen, copy the `env_files` from `$AGENT_LOOP_MAIN_CHECKOUT`, and run codegen (for example `prisma generate`).
- **`settings.json`**: merge the template's `extraKnownMarketplaces` and `enabledPlugins` keys into the existing file. Never drop keys that are already there.
- **The repo's `CLAUDE.md`**: append the template's Verification section if it is missing. Only do this if the repo tracks `CLAUDE.md` itself.

Touch nothing outside the target repo. Never edit a workspace `CLAUDE.md` or `.memory/`.

## 5. Prove it

Write the files and run the proof **in the same turn**, with no stop in between. Once `.claude/verify.sh` exists, the repo counts as opted in. At your next stop the gate runs your draft in the main checkout.

If the gate fires during onboarding, it is reporting on your draft setup. **It never permits editing the app's code.**

Write two probes in the scratchpad. Each probe is a folder that mirrors repo paths:

- **type**: an existing, commonly edited source file with a type or lint error added. Copy the whole file and add the error.
- **test**: a failing test, written in the repo's test runner style, next to an existing test.

```bash
bash "${CLAUDE_SKILL_DIR}/prove.sh" --probe type=<dir> --probe test=<dir> <repo>
```

In a throwaway worktree it checks four things:

- worktree setup runs
- the checks pass on the current code, and in under 3 minutes
- the checks change no files
- each probe, committed the way finished work is, makes the checks fail

It also checks that every risky path matches real files. The main checkout is never touched.

A probe counts as caught only if the error line it prints names the probe's file or the error you planted. A failure for some other reason (a missing tool, a setup error) proves nothing.

- **Exit 1:** fix the setup and run the proof again. Never weaken a check or a probe to get a pass.
- **Exit 3** (the checks already fail on the current code): stop. Tell the person what fails. Don't ship a gate that would block every session. Offer to fix the code first.
- **Not proven and you're stopping** (exit 3, or giving up on exit 1): move the files you wrote out of the repo into the scratchpad before the turn ends, and list them in the report. A red draft left in `.claude/` blocks every later session in this repo.

## 6. Ship

**Local only:** don't commit or open a PR. Run the proof again with `--register` and the same probes:

```bash
bash "${CLAUDE_SKILL_DIR}/prove.sh" --register --probe type=<dir> --probe test=<dir> <repo>
```

This records the setup, so the guards keep protecting the repo even if a file goes missing, and session start warns about missing files. After that, agents can't edit or delete these files. A person changes them by starting a session with `AGENT_LOOP_ALLOW_SETUP=1` (set when starting Claude, or in `settings.local.json` env for VS Code). Give the person the report below in place of a PR body, and tell them to run `install-git-hook.sh`.

**Committed:** commit only the files you wrote, on a branch named `chore/agent-loop-setup`. Ship with the `ship-pr` skill. It will be `needs-human`, because it changes `.claude/`, so a person reviews every setup.

Use this as the PR body:

- **Found:** the facts you used.
- **Decided:** each choice and the reason for it.
- **Proof:** the output of `prove.sh`.
- **Open:** anything you couldn't settle.

Then tell the person:

- after the merge, run `install-git-hook.sh` (with `--workspace <dir>` for a workspace)
- in a workspace, enable the plugin in the workspace root's settings
- in 2–3 weeks, run the `tune-repo` skill
