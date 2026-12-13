---
name: ship-pr
description: Ship finished, committed work as a pull request. Use when a coding task is done and should be merged or handed in for review. It merges routine changes and leaves risky ones (schema, infra, agent rules, large diffs, failing or missing checks) for a human. Never merge any other way.
---
# Ship a pull request

Use this only after the `definition-of-done` skill is satisfied.

1. Work on a branch, not the default branch. Commit everything; the script refuses a dirty tree.
2. Write a short PR description to a temp file: what changed, why, and how you verified it.
3. Run:
   ```
   bash "${CLAUDE_SKILL_DIR}/ship-pr.sh" --title "<one-line title>" --body-file <file>
   ```
   Add `--dry-run` first if you want to see the decision without pushing.
4. Report the outcome as the script prints it:
   - **routine:** the PR was merged. Give the link.
   - **needs-human:** the PR is open with the `needs-human` label. Give the link and each reason. Do not try to get around a reason, e.g. by splitting the change to slip under the size limit or editing `.claude/risky-paths`.

Never run `gh pr merge` yourself; a hook blocks it.

Per repo (optional): `.claude/risky-paths` lists glob patterns that always need a human (replaces the schema/infra defaults; `.claude/`, `.github/` and `CODEOWNERS` stay risky regardless). `.claude/reviewers` lists GitHub logins to request review from. Size limits: `AGENT_LOOP_MAX_FILES` (default 30), `AGENT_LOOP_MAX_LINES` (default 400).
