#!/usr/bin/env bash
# Prove a repo's agent-loop setup works before it ships: in a throwaway worktree, the checks pass
# on the current code, leave the tree unchanged, and fail on each planted error. Also checks that
# every risky-paths pattern matches real files. The main checkout is never touched.
#
# Usage: prove.sh [--globs-only] [--register] [--probe NAME=DIR]... [repo]
#   --register        for a local-only setup (git-ignored .claude/): once proven with probes,
#                     record it so the guards keep protecting it and session start notices
#                     missing files. Only a person can change the setup afterwards.
#   --probe NAME=DIR  DIR mirrors repo paths; its files are copied in and committed, then the
#                     checks must FAIL. Use one probe per kind of error (type error, failing test).
# Exit: 0 all proven, 1 something missed or wrong, 3 checks can't run or already fail on main.
set -uo pipefail
hooks="$(cd "$(dirname "$0")/../../hooks" && pwd)"
. "$hooks/repos.sh"
globs_only=0 register=0 probes=() repo=.
while [ $# -gt 0 ]; do
  case $1 in
    --globs-only) globs_only=1; shift ;;
    --register) register=1; shift ;;
    --probe) probes+=("$2"); shift 2 ;;
    *) repo=$1; shift ;;
  esac
done
root=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || { echo "prove: not a git repo: $repo" >&2; exit 3; }
bad=0
say() { echo "$1 $2"; [ "$1" = FAIL ] && bad=1; return 0; }

# 1. Risky-path coverage, with ship-pr's own matcher.
if [ -f "$root/.claude/risky-paths" ]; then
  files=$(git -C "$root" ls-files)
  while IFS= read -r p; do
    n=0
    while IFS= read -r f; do path_matches "$f" "$p" && n=$((n+1)); done <<< "$files"
    if [ "$n" -gt 0 ]; then say PASS "risky path $p matches $n files"; else say FAIL "risky path $p matches no files (typo or stale?)"; fi
  done < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$root/.claude/risky-paths" | grep -v '^$')
else
  say INFO "no .claude/risky-paths; ship-pr uses its built-in defaults"
fi
if [ "$globs_only" = 1 ]; then [ "$bad" = 0 ] && echo "RESULT proven" || echo "RESULT not proven: fix each FAIL above"; exit $bad; fi

[ -f "$root/.claude/verify.sh" ] || { echo "prove: $root/.claude/verify.sh is missing" >&2; exit 3; }
tmp=$(mktemp -d); wt="$tmp/wt"
cleanup() { git -C "$root" worktree remove --force "$wt" >/dev/null 2>&1; git -C "$root" worktree prune; rm -rf "$tmp"; }
trap cleanup EXIT
# Prove the default branch, not whatever branch the main checkout happens to be on.
start=$(git -C "$root" rev-parse -q --verify origin/HEAD || git -C "$root" rev-parse HEAD)
git -C "$root" worktree add -q --detach "$wt" "$start" || exit 3
say INFO "proving $(git -C "$root" rev-parse --abbrev-ref origin/HEAD 2>/dev/null || echo HEAD) at ${start:0:8}"
g() { git -C "$wt" -c user.name=agent-loop -c user.email=agent-loop@localhost "$@"; }
if git -C "$root" check-ignore -q --no-index .claude/verify.sh; then
  # Local-only setup: leave the worktree without it, so the scripts run from the main checkout
  # exactly as the gate will run them there.
  say INFO "local-only setup: running the main checkout's scripts from the worktree, as the gate does"
else
  # The new setup is usually uncommitted: copy it in and commit it, so the tree starts clean.
  mkdir -p "$wt/.claude"
  (cd "$root/.claude" && tar cf - --exclude worktrees --exclude settings.local.json .) | (cd "$wt/.claude" && tar xf -)
  g add -A .claude 2>/dev/null && { g diff --cached --quiet || g commit -q --no-verify -m "agent-loop setup under test"; }
fi
vs=$(setup_file "$wt" verify.sh) ws=$(setup_file "$wt" worktree-setup.sh)

timed() { # label cmd... -> runs throttled like the gate; sets $out, $secs; returns the command's status
  local t0=$(date +%s) rc
  out=$(cd "$wt" && AGENT_LOOP_MAIN_CHECKOUT="$root" bash "$hooks/run-limited.sh" "$@" 2>&1); rc=$?
  secs=$(( $(date +%s) - t0 )); return $rc
}

# 2. Worktree setup (parallel sessions start from a bare checkout).
if [ -f "$ws" ]; then
  if timed bash "$ws"; then say PASS "worktree setup ran in ${secs}s"
  else say FAIL "worktree setup failed after ${secs}s:"; printf '%s\n' "$out" | tail -n 30; exit 3; fi
else
  say INFO "no .claude/worktree-setup.sh; the checks run in a bare worktree"
fi

# 3. The checks pass on the current code and change no files.
before=$(git -C "$wt" status --porcelain)
if timed bash "$vs"; then say PASS "checks pass on the current code in ${secs}s"
else
  say FAIL "checks already fail on the current code (${secs}s), so the gate would block every session:"
  printf '%s\n' "$out" | tail -n 40; exit 3
fi
[ "$secs" -le 180 ] || say WARN "checks took ${secs}s; aim for under 3 minutes (related tests only, cached builds)"
after=$(git -C "$wt" status --porcelain)
if [ "$before" = "$after" ]; then say PASS "checks leave the tree unchanged"
else say FAIL "checks changed files (a --fix or --write step?); the gate and ship-pr would never see a clean tree:"; diff <(echo "$before") <(echo "$after") | head -20; fi

# 4. Each planted error is caught. Committed, like an agent's finished work, so checks that only
# look at uncommitted changes miss it here too.
for spec in ${probes[@]+"${probes[@]}"}; do
  name=${spec%%=*} dir=${spec#*=}
  [ -d "$dir" ] || { say FAIL "probe $name: no such directory $dir"; continue; }
  (cd "$dir" && tar cf - .) | (cd "$wt" && tar xf -)
  g add -A && g commit -q --no-verify -m "probe $name"
  if timed bash "$vs"; then say FAIL "probe $name was NOT caught: the checks passed with it planted"
  else say PASS "probe $name caught in ${secs}s: $(printf '%s\n' "$out" | grep -m1 -iE 'error|fail|✗|×' | cut -c1-160)"; fi
  g reset -q --hard HEAD~1; g clean -qfd
done
[ ${#probes[@]} -gt 0 ] || say WARN "no probes given; nothing shows the checks catch errors"
[ "$bad" = 0 ] && echo "RESULT proven" || echo "RESULT not proven: fix each FAIL above"
if [ "$register" = 1 ]; then
  if [ "$bad" = 0 ] && [ ${#probes[@]} -gt 0 ]; then
    m=$(setup_marker "$root"); mkdir -p "$(dirname "$m")"
    (cd "$root/.claude" && for f in verify.sh risky-paths ship-base size-limits protected-branches worktree-setup.sh reviewers; do
       [ -e "$f" ] && echo "$f"; done) > "$m"
    echo "REGISTERED local setup: $(tr '\n' ' ' < "$m")"
  else
    echo "NOT REGISTERED: registering needs a full proof with probes"
  fi
fi
exit $bad
