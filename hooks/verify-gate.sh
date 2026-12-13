#!/usr/bin/env bash
# Stop hook: the agent may not finish while the repo's own checks fail.
# Opt-in per repo: runs <repo>/.claude/verify.sh when it exists and is executable.
# Exit 2 = block the stop; stderr goes back to the agent so it fixes the failure itself.
set -u
input=$(cat)
[ "${AGENT_LOOP_SKIP:-0}" = 1 ] && exit 0

root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
verify="$root/.claude/verify.sh"
[ -x "$verify" ] || exit 0

state="$(git -C "$root" rev-parse --absolute-git-dir)/agent-loop"
mkdir -p "$state"

# Skip when nothing changed since the last passing run (Q&A turns cost nothing).
fp=$( { git -C "$root" rev-parse HEAD 2>/dev/null
        git -C "$root" diff HEAD 2>/dev/null
        cd "$root" && git ls-files -o --exclude-standard -z | xargs -0 shasum 2>/dev/null
      } | shasum | cut -d' ' -f1 )
[ "$(cat "$state/passed" 2>/dev/null)" = "$fp" ] && exit 0

sid=$(printf '%s' "$input" | sed -n 's/.*"session_id" *: *"\([^"]*\)".*/\1/p')
fails="$state/fails-${sid:-nosession}"

limit="$(cd "$(dirname "$0")" && pwd)/run-limited.sh"
if out=$(cd "$root" && bash "$limit" "$verify" 2>&1); then
  echo "$fp" > "$state/passed"
  rm -f "$fails"
  exit 0
fi

n=$(( $(cat "$fails" 2>/dev/null || echo 0) + 1 ))
max=${AGENT_LOOP_MAX_RETRIES:-3}
if [ "$n" -gt "$max" ]; then
  rm -f "$fails"
  printf '{"systemMessage":"agent-loop: checks still failing after %s fix attempts; handing back to a human."}\n' "$max"
  exit 0
fi
echo "$n" > "$fails"

{
  echo "agent-loop: .claude/verify.sh failed (attempt $n of $max). Fix the cause; do not weaken, skip or delete checks."
  printf '%s\n' "$out" | tail -n 80
} >&2
exit 2
