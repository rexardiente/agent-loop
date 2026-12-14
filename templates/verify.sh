#!/usr/bin/env bash
# Copy to <repo>/.claude/verify.sh and chmod +x. The agent-loop Stop hook runs it
# whenever the agent tries to finish with changes. Exit non-zero on any failure.
# Keep it fast (under a few minutes): lint, typecheck, unit tests. Slow e2e belongs in CI.
set -euo pipefail
# The plugin runs this under hooks/run-limited.sh, which exports AGENT_LOOP_CPUS and
# AGENT_LOOP_HEAP_MB. Use them so tests never take every core or all the RAM.
export NODE_OPTIONS="${NODE_OPTIONS:-} --max-old-space-size=${AGENT_LOOP_HEAP_MB:-2048}"
npm run -s lint
npm run -s typecheck
npx vitest run --maxWorkers="${AGENT_LOOP_CPUS:-2}"   # jest: --maxWorkers too; pytest-xdist: -n "$AGENT_LOOP_CPUS"
# Slow suite? Test only what this branch changed since it left the base branch. Committed work
# counts too: the agent commits before it stops, so never compare with uncommitted changes only.
# base=$(git merge-base HEAD "$(git symbolic-ref -q --short refs/remotes/origin/HEAD || echo origin/main)")
# npx vitest run --changed "$base" --passWithNoTests     # jest: npx jest --changedSince="$base" --passWithNoTests
