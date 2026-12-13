## Agent loop (agent-loop plugin)
- This workspace holds several repos. A repo uses the agent loop only if it has `.claude/verify.sh`; follow that repo's own `CLAUDE.md` and `.claude/` files.
- In an opted-in repo: follow the `definition-of-done` skill, and ship with the `ship-pr` skill run from inside that repo (`cd <repo>` first), one PR per repo. Never run `gh pr merge` or push to a protected branch yourself.
- In other repos, work as that repo's own rules say.
