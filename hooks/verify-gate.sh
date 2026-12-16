#!/usr/bin/env bash
# Stop hook: the agent may not finish while a repo's own checks fail.
# Opt-in per repo: runs <repo>/.claude/verify.sh when it exists and is executable.
# Covers the session's repo plus every independent repo one level down (cloned or symlinked;
# a workspace root may itself be a repo), checking each that opted in and changed since its
# last pass and since the session started (session-baseline.sh).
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

. "$(dirname "$0")/repos.sh"
repos=() seen=" "
add_repo() { local real; real=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  case "$seen" in *" $real "*) return 0 ;; esac; seen+="$real "; repos+=("$1"); }
while IFS= read -r r; do add_repo "$r"; done < <(list_repos "$base")
# Repos this session touched outside the workspace (worktrees elsewhere), from track-touched.py.
registry="${AGENT_LOOP_STATE:-${TMPDIR:-/tmp}/agent-loop-sessions}/$sid"
if [ -n "$sid" ] && [ -f "$registry" ]; then
  while IFS= read -r r; do [ -n "$r" ] && add_repo "$r"; done < "$registry"
fi
own=$(git -C "$base" rev-parse --show-toplevel 2>/dev/null || true)

blocked=0 exhausted=() report=
for root in ${repos[@]+"${repos[@]}"}; do
  verify=$(setup_file "$root" verify.sh)
  [ -e "$verify" ] || continue  # exists is enough: chmod -x must not switch the gate off
  state=$(state_dir "$root")
  # Catch up on moves onto others' pushed work that no PostToolUse hook saw (rebaseline.py).
  if [ -n "$sid" ] && [ "$(cat "$state/head-$sid" 2>/dev/null)" != "$(git -C "$root" rev-parse -q --verify HEAD 2>/dev/null)" ]; then
    python3 "$(dirname "$0")/rebaseline.py" --repo "$root" --session "$sid" >/dev/null 2>&1 || true
  fi
  fp=$(fingerprint "$root")
  # Skip when nothing changed since the last passing run (Q&A turns cost nothing), or since
  # this session started: work already sitting in a repo isn't this session's to fix.
  [ "$(cat "$state/passed" 2>/dev/null)" = "$fp" ] && continue
  [ -n "$sid" ] && [ "$(cat "$state/baseline-$sid" 2>/dev/null)" = "$fp" ] && continue
  # With a session baseline, only repos this session touched (track-touched.py) are its to fix:
  # another session's changes in the same workspace don't block this one. Without a baseline
  # (plugin enabled mid-session), tracking may be incomplete, so every changed repo is checked.
  # The session's own repo is never scoped: single-repo sessions don't depend on tracking.
  if [ "$root" != "$own" ] && [ -n "$sid" ] && [ -e "$state/baseline-$sid" ] && [ ! -e "$state/touched-$sid" ]; then continue; fi

  fails="$state/fails-${sid:-nosession}"
  t0=$(date +%s)
  if ! setup_out=$(ensure_setup "$root" 2>&1); then
    out="worktree setup (.claude/worktree-setup.sh) failed, so the checks could not run:
$setup_out"
  elif out=$(cd "$root" && bash "$limit" bash "$verify" 2>&1); then
    echo "$fp" > "$state/passed"
    rm -f "$fails"
    gate_log "$state" pass "$t0" "$sid" "$fp" ""
    continue
  fi

  n=$(( $(cat "$fails" 2>/dev/null || echo 0) + 1 ))
  name=$(basename "$root")
  gate_log "$state" "$([ "$n" -gt "$max" ] && echo exhausted || echo fail)" "$t0" "$sid" "$fp" "$out"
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
  # The hand-back message below reaches only the person, so the agent is told on its last attempt.
  [ "$n" -lt "$max" ] || report+="Last attempt. If agent-loop itself caused this (not the code or the repo's own checks), report it with the send-feedback skill.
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
