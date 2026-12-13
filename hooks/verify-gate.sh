#!/usr/bin/env bash
# Stop hook: the agent may not finish while a repo's own checks fail.
# Opt-in per repo: runs <repo>/.claude/verify.sh when it exists and is executable.
# Session in a repo: checks that repo. Session in a workspace (a folder of repos, not itself a
# repo): checks every repo one level down, cloned there or symlinked in, that opted in and
# changed since its last pass.
# Exit 2 = block the stop; stderr goes back to the agent so it fixes the failure itself.
set -u
input=$(cat)
[ "${AGENT_LOOP_SKIP:-0}" = 1 ] && exit 0

field() { printf '%s' "$input" | sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p"; }
sid=$(field session_id)
base=${CLAUDE_PROJECT_DIR:-$(field cwd)}
base=${base:-$(pwd)}
limit="$(cd "$(dirname "$0")" && pwd)/run-limited.sh"
max=${AGENT_LOOP_MAX_RETRIES:-3}

repos=()
if top=$(git -C "$base" rev-parse --show-toplevel 2>/dev/null); then
  repos=("$top")
else
  for d in "$base"/*/; do
    top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || continue
    # Only a repo's own root, not a folder inside some parent repo. Symlinked repos count:
    # pwd -P resolves the link, and the link path is kept so reports use the workspace name.
    [ "$top" = "$(cd "$d" && pwd -P)" ] || continue
    repos+=("${d%/}")
  done
fi

blocked=0 exhausted=() report=
for root in ${repos[@]+"${repos[@]}"}; do
  verify="$root/.claude/verify.sh"
  [ -x "$verify" ] || continue
  state="$(git -C "$root" rev-parse --absolute-git-dir)/agent-loop"
  mkdir -p "$state"

  # Skip when nothing changed since the last passing run (Q&A turns cost nothing).
  fp=$( { git -C "$root" rev-parse HEAD 2>/dev/null
          git -C "$root" diff HEAD 2>/dev/null
          cd "$root" && git ls-files -o --exclude-standard -z | xargs -0 shasum 2>/dev/null
        } | shasum | cut -d' ' -f1 )
  [ "$(cat "$state/passed" 2>/dev/null)" = "$fp" ] && continue

  fails="$state/fails-${sid:-nosession}"
  if out=$(cd "$root" && bash "$limit" "$verify" 2>&1); then
    echo "$fp" > "$state/passed"
    rm -f "$fails"
    continue
  fi

  n=$(( $(cat "$fails" 2>/dev/null || echo 0) + 1 ))
  name=$(basename "$root")
  if [ "$n" -gt "$max" ]; then
    rm -f "$fails"
    exhausted+=("$name")
    continue
  fi
  echo "$n" > "$fails"
  blocked=1
  report+="agent-loop: $name/.claude/verify.sh failed (attempt $n of $max). Fix the cause; do not weaken, skip or delete checks.
$(printf '%s\n' "$out" | tail -n 80)
"
done

if [ "$blocked" = 1 ]; then
  printf '%s' "$report" >&2
  exit 2
fi
if [ ${#exhausted[@]} -gt 0 ]; then
  printf '{"systemMessage":"agent-loop: checks still failing in %s after %s fix attempts; handing back to a human."}\n' "${exhausted[*]}" "$max"
fi
exit 0
