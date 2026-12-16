---
name: ship-pr
description: Ship finished, committed work as a pull request. Use when a coding task is done and should be merged or handed in for review. It merges routine changes and leaves risky ones (schema, infra, agent rules, large diffs, failing or missing checks) for a human. Never merge any other way.
---
# Ship a pull request

Use this only after the `definition-of-done` skill is satisfied.

1. Run it from inside the repo you changed (`cd <repo>` first in a multi-repo workspace), once per repo. Work on a feature branch, not the base or a protected branch. Commit everything; the script refuses a dirty tree.
2. Write a short PR description to a temp file: what changed, why, and how you verified it.
3. Run:
   ```
   bash "${CLAUDE_SKILL_DIR}/ship-pr.sh" --title "<one-line title>" --body-file <file>
   ```
   Add `--dry-run` first if you want to see the decision without pushing.
   It rebases onto the latest base first. If that conflicts, the PR goes to a human; don't force it.
4. Report the outcome as the script prints it:
   - **routine:** the PR was merged. Give the link.
   - **needs-human:** the PR is open with the `needs-human` label. Give the link and each reason. Do not try to get around a reason, e.g. by splitting the change to slip under the size limit or editing `.claude/risky-paths`. If the person asks you to merge it:
     - Session started with `AGENT_LOOP_ALLOW_MERGE=1`: merge that PR only, and say which reasons you are overriding on their word. Merge it by number, as a command on its own. A PR into a protected branch other than the ship-base is still blocked: hand over the command as below.
     - Any other session: their ask isn't enough, because the guard blocks you. Give them the command to run themselves, `! gh pr merge <number> -R <owner/repo> --squash` (or the merge method the repo uses), with the reasons they are overriding.
   - **neither, with an error:** if the message doesn't tell you what to fix (uncommitted changes, wrong branch, someone's fix-ups), ship-pr itself broke. Tell the person, then use the `send-feedback` skill.

Apart from that one case, never run `gh pr merge` yourself, and never push to the base or a protected branch; hooks block both.

Per repo: `.claude/ship-base` names the only branch routine PRs merge into (the base defaults to it). `.claude/protected-branches` lists globs that never take an agent merge; without it, the default branch is protected whenever ship-base differs from it. A PR into any other base, or into a protected one, is `needs-human`.

Per repo (optional): `.claude/risky-paths` lists glob patterns that always need a human (replaces the schema, infra, dependency and auth defaults; `.claude/`, `.github/`, `CODEOWNERS` and `.env*` stay risky regardless). `.claude/reviewers` lists GitHub logins to request review from. Size limits: `AGENT_LOOP_MAX_FILES` (default 30), `AGENT_LOOP_MAX_LINES` (default 400).
