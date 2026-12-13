#!/usr/bin/env bash
# Copy to <repo>/.claude/verify.sh and chmod +x. The agent-loop Stop hook runs it
# whenever the agent tries to finish with changes. Exit non-zero on any failure.
# Keep it fast (under a few minutes): lint, typecheck, unit tests. Slow e2e belongs in CI.
set -euo pipefail
npm run -s lint
npm run -s typecheck
npm test --silent
