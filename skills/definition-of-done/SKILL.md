---
name: definition-of-done
description: The team's bar for finishing a coding task. Use before reporting any code change as done, fixed or complete, and when unsure what "good code" means in this repo.
---
# Definition of done

A change is done when all of these hold. Not before.

1. **It does the whole task.** Callers, tests, fixtures, config and exports your change affects are updated too.
2. **New logic has a test.** A branch, loop, parser, money or security code gets at least one small test that fails without your change.
3. **The repo's checks pass.** Run them yourself with `bash "${CLAUDE_PLUGIN_ROOT}/hooks/run-limited.sh" bash .claude/verify.sh`, or put the commands from CLAUDE.md after `run-limited.sh` if there is no `verify.sh`. Allow a 10-minute timeout: it may wait for another session's checks. The Stop hook will run it anyway and block you if it fails.
4. **Checks were not weakened.** Never skip, delete or loosen a test, add `any`/`# type: ignore`, or disable a lint rule to get green. If a check is truly wrong, stop and say why.
5. **A second pair of eyes looked.** For anything beyond a trivial edit, spawn the `verifier` subagent with the task and changed files. Fix every FAIL finding, then re-run it, at most twice per task; after that, report what is left.
6. **Ship through `ship-pr`.** When the work should go out as a PR, use the `ship-pr` skill. It merges routine changes and leaves risky ones for a person. Never merge any other way, except a PR the person explicitly asks you to merge in this session when they started it with `AGENT_LOOP_ALLOW_MERGE=1`.
7. **Don't max out the machine.** Run checks through `run-limited.sh` as in step 3. It queues runs and sets the caps; `.claude/verify.sh` on its own does neither. Never run bare `npm test`/`vitest`/`jest`/`pytest -n auto`. When you need a single test, run just that file. Never start test runs in parallel or in the background. Cap workers to `$AGENT_LOOP_CPUS` (default: half the cores).
8. **The report is honest.** Say what you verified, how, and what you did not check.

If a repo has no `.claude/verify.sh`, say so in your report and suggest adding one (template in the agent-loop repo: `templates/verify.sh`).
