#!/usr/bin/env bash
# Open a PR for the current branch, then merge it if routine or hand it to a human if risky.
# Usage: ship-pr.sh [--title T] [--body-file F] [--base BRANCH] [--dry-run]
# Risky = touches a path in .claude/risky-paths (or the defaults below), or is too big,
#         or the repo has no .claude/verify.sh, or verify.sh fails.
set -euo pipefail

title= body_file= base= dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --title) title=$2; shift 2 ;;
    --body-file) body_file=$2; shift 2 ;;
    --base) base=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) echo "ship-pr: unknown argument $1" >&2; exit 64 ;;
  esac
done

root=$(git rev-parse --show-toplevel)
cd "$root"
branch=$(git rev-parse --abbrev-ref HEAD)
[ -n "$base" ] || base=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name)
[ "$branch" != "$base" ] || { echo "ship-pr: on $base; create a branch first" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "ship-pr: uncommitted changes; commit first" >&2; exit 1; }

git fetch -q origin "$base"
range="origin/$base...HEAD"
files=$(git diff --name-only "$range")
[ -n "$files" ] || { echo "ship-pr: no changes against $base" >&2; exit 1; }

reasons=()

# Always risky: the safeguards themselves, plus schema/infra defaults when the repo lists none.
always=('.claude/**' '.github/**' 'CODEOWNERS' '**/CODEOWNERS')
if [ -f .claude/risky-paths ]; then
  patterns=("${always[@]}")
  while IFS= read -r p; do patterns+=("$p"); done < <(grep -vE '^[[:space:]]*(#|$)' .claude/risky-paths || true)
else
  patterns=("${always[@]}" '**/migrations/**' '**/schema.prisma' '**/*.sql' 'infra/**'
            'package.json' '**/package.json' '*lock*' '**/*lock*' 'Dockerfile' '**/Dockerfile' '**/docker-compose*')
fi

matches() { # bash [[ == ]] lets * cross "/"; also try "**/x" as plain "x" so root files match
  local f=$1 p=$2
  [[ $f == $p ]] && return 0
  [[ $p == '**/'* && $f == ${p#'**/'} ]] && return 0
  return 1
}
while IFS= read -r f; do
  for p in "${patterns[@]}"; do
    if matches "$f" "$p"; then reasons+=("touches $f ($p)"); break; fi
  done
done <<< "$files"

nfiles=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
nlines=$(git diff --numstat "$range" | awk '{a+=($1=="-"?0:$1)+($2=="-"?0:$2)} END{print a+0}')
max_files=${AGENT_LOOP_MAX_FILES:-30} max_lines=${AGENT_LOOP_MAX_LINES:-400}
[ "$nfiles" -le "$max_files" ] || reasons+=("$nfiles files changed (limit $max_files)")
[ "$nlines" -le "$max_lines" ] || reasons+=("$nlines lines changed (limit $max_lines)")

if [ ! -x .claude/verify.sh ]; then
  reasons+=("repo has no .claude/verify.sh, so nothing verified it")
  verify="none"
elif out=$(bash "$(cd "$(dirname "$0")/../../hooks" && pwd)/run-limited.sh" .claude/verify.sh 2>&1); then
  verify="passed"
else
  reasons+=(".claude/verify.sh failed")
  verify="FAILED"
  printf '%s\n' "$out" | tail -n 40 >&2
fi

if [ ${#reasons[@]} -eq 0 ]; then decision=routine; else decision=needs-human; fi

summary="### agent-loop
- Decision: **$decision**
- Checks (.claude/verify.sh): $verify
- Size: $nfiles files, $nlines lines"
for r in ${reasons[@]+"${reasons[@]}"}; do summary+="
- Needs a human: $r"; done

echo "$summary"
[ "$dry" = 1 ] && exit 0

body=$( { [ -n "$body_file" ] && cat "$body_file"; echo; echo "$summary"; } )
git push -q -u --force-with-lease origin "$branch"  # branch may have been rebased since the last ship
if gh pr view "$branch" >/dev/null 2>&1; then
  gh pr edit "$branch" --body "$body" >/dev/null
else
  args=(--base "$base" --head "$branch" --body "$body")
  if [ -n "$title" ]; then args+=(--title "$title"); else args+=(--title "$(git log -1 --format=%s)"); fi
  gh pr create "${args[@]}" >/dev/null
fi
url=$(gh pr view "$branch" --json url -q .url)

# If the repo has its own CI, its result is an independent second gate: wait for it.
ci_wait=${AGENT_LOOP_CI_WAIT:-1800} ci_poll=${AGENT_LOOP_CI_POLL:-20} ci_grace=${AGENT_LOOP_CI_GRACE:-90}
[ "$ci_poll" -ge 1 ] || ci_poll=1  # 0 would never advance the clock
if [ "$decision" = routine ] && [ "$ci_wait" -gt 0 ]; then
  waited=0 counts=
  while :; do
    counts=$(gh pr checks "$branch" --json bucket -q '[.[].bucket]|group_by(.)|map({(.[0]):length})|add // {}' 2>/dev/null || echo '{}')
    total=$(printf '%s' "$counts" | { grep -oE '[0-9]+' || true; } | awk '{a+=$1} END{print a+0}')
    if [ "$total" -eq 0 ] && [ "$waited" -ge "$ci_grace" ]; then break; fi  # repo has no CI
    if [ "$total" -gt 0 ] && ! printf '%s' "$counts" | grep -q '"pending"'; then break; fi
    if [ "$waited" -ge "$ci_wait" ]; then counts='{"timeout":1}'; break; fi
    sleep "$ci_poll"; waited=$(( waited + ci_poll ))
  done
  if printf '%s' "$counts" | grep -qE '"(fail|cancel|timeout)"'; then
    decision=needs-human
    gh pr comment "$branch" --body "agent-loop: CI did not pass ($counts), so this was not merged." >/dev/null
  fi
fi

if [ "$decision" = routine ]; then
  gh pr merge "$branch" --squash --delete-branch
  echo "ship-pr: merged $url"
else
  gh label create needs-human --color D93F0B --description "agent-loop: a person must review" >/dev/null 2>&1 || true
  gh pr edit "$branch" --add-label needs-human >/dev/null
  if [ -f .claude/reviewers ]; then
    while IFS= read -r r; do
      [ -n "$r" ] && gh pr edit "$branch" --add-reviewer "$r" >/dev/null 2>&1 || true
    done < <(grep -vE '^[[:space:]]*(#|$)' .claude/reviewers || true)
  fi
  echo "ship-pr: needs a human, not merged: $url"
fi
