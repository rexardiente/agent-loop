#!/usr/bin/env bash
# PreToolUse(Bash): agents ship through the ship-pr skill, never by merging directly.
cmd=$(cat)
if printf '%s' "$cmd" | grep -qE 'gh[[:space:]]+pr[[:space:]]+merge|gh[[:space:]]+api[^"]*pulls/[0-9]+/merge'; then
  echo "agent-loop: don't merge directly. Ship with the ship-pr skill; it merges routine changes and hands risky ones to a human." >&2
  exit 2
fi
exit 0
