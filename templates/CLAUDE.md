## Verification
- Checks: `.claude/verify.sh` (lint, typecheck, unit tests). Must pass before any task is done.
- Ship only with the `ship-pr` skill. Routine PRs merge into the branch in `.claude/ship-base`; never push to it or to a protected branch.
- Follow the `definition-of-done` skill. Use the `verifier` subagent for non-trivial changes.
