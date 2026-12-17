#!/usr/bin/env bash
# Open a PR for the current branch, then merge it if routine or hand it to a human if risky.
# Usage: ship-pr.sh [--title T] [--body-file F] [--base BRANCH] [--dry-run]
# Base = --base, else .claude/ship-base, else the repo's default branch.
# Risky = touches a path in .claude/risky-paths (or the defaults below), or is too big,
#         or the repo has no .claude/verify.sh, or verify.sh fails,
#         or the base is not the declared ship-base, or the base is a protected branch.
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

# Checked before anything is pushed, so a bad value can't strand an open PR.
method=${AGENT_LOOP_MERGE_METHOD:-squash}
case "$method" in squash|merge|rebase) ;; *) echo "ship-pr: AGENT_LOOP_MERGE_METHOD must be squash, merge or rebase" >&2; exit 64 ;; esac

# A workspace root can itself be a repo with no commits: nothing to ship there either.
root=$(git rev-parse --show-toplevel 2>/dev/null) && git rev-parse -q --verify HEAD >/dev/null || {
  echo "ship-pr: $(pwd) is not inside a git repo with commits. In a multi-repo workspace, cd into the repo you changed first (cd <repo> && bash .../ship-pr.sh ...), one PR per repo." >&2
  exit 1; }
cd "$root"
branch=$(git rev-parse --abbrev-ref HEAD)
. "$(cd "$(dirname "$0")/../../hooks" && pwd)/repos.sh"
lines() { [ -f "$1" ] && grep -vE '^[[:space:]]*(#|$)' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' || true; }

# Which branch may agents merge into? Declared in .claude/ship-base (e.g. "development" in a
# git-flow repo, "main" in a trunk-based one). .claude/** is always risky, so an agent can't
# change it without a human.
ship_base=$(lines "$(setup_file "$root" ship-base)" | head -n 1)
default=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)
[ -n "$default" ] || default=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name 2>/dev/null || true)
[ -n "$base" ] || base=${ship_base:-$default}
[ -n "$base" ] || { echo "ship-pr: can't tell the base branch; pass --base or add .claude/ship-base" >&2; exit 1; }

# Protected branches never take an agent merge. Listed globs win; otherwise, when ship-base
# differs from the default branch (git-flow), the default branch is the protected one.
protected=()
if [ -f "$(setup_file "$root" protected-branches)" ]; then
  while IFS= read -r p; do protected+=("$p"); done < <(lines "$(setup_file "$root" protected-branches)")
elif [ -n "$ship_base" ] && [ -n "$default" ] && [ "$ship_base" != "$default" ]; then
  protected=("$default")
fi
is_protected() { local p; for p in ${protected[@]+"${protected[@]}"}; do [[ $1 == $p ]] && return 0; done; return 1; }

[ "$branch" != "$base" ] || { echo "ship-pr: on $base; create a branch first" >&2; exit 1; }
! is_protected "$branch" || { echo "ship-pr: on protected branch $branch; create a branch first" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "ship-pr: uncommitted changes; commit first" >&2; exit 1; }

git fetch -q origin "$base"
# Parallel sessions: the base may have moved since this branch started. Ship on top of it, so the
# checks and CI test what will actually merge. A conflict goes to a human, branch left as it was.
rebase_note=
if ! git merge-base --is-ancestor "origin/$base" HEAD; then
  if [ "$dry" = 1 ]; then
    rebase_note="behind origin/$base; a real run rebases first"
  elif git rebase -q "origin/$base" >/dev/null 2>&1; then
    rebase_note="rebased onto the latest origin/$base"
  else
    git rebase --abort >/dev/null 2>&1 || true
    rebase_note="CONFLICTS"
  fi
fi
range="origin/$base...HEAD"
files=$(git diff --name-only "$range")
[ -n "$files" ] || { echo "ship-pr: no changes against $base" >&2; exit 1; }

reasons=()
[ "$rebase_note" != CONFLICTS ] || reasons+=("conflicts with the latest $base; rebase by hand (another session changed the same lines)")

if [ -n "$ship_base" ] && [ "$base" != "$ship_base" ]; then
  reasons+=("base $base is not the declared ship-base ($ship_base)")
fi
if is_protected "$base"; then
  reasons+=("base $base is a protected branch")
fi
if [ -z "$ship_base" ] && git ls-remote --exit-code --heads origin develop development >/dev/null 2>&1; then
  reasons+=("repo has a develop branch but no .claude/ship-base; declare which branch agents merge into")
fi

# Always risky: the safeguards themselves and secrets. The rest are defaults a repo's own
# .claude/risky-paths replaces.
always=('.claude/**' '.github/**' 'CODEOWNERS' '**/CODEOWNERS' '.env*' '**/.env*')
if [ -f "$(setup_file "$root" risky-paths)" ]; then
  patterns=("${always[@]}")
  while IFS= read -r p; do patterns+=("$p"); done < <(lines "$(setup_file "$root" risky-paths)")
else
  patterns=("${always[@]}"
            # schema and data
            '**/migrations/**' '**/schema.prisma' '**/*.sql' '**/schema.rb'
            # infra
            'infra/**' '**/*.tf' 'Dockerfile' '**/Dockerfile' '**/docker-compose*'
            # dependencies: manifests and lockfiles
            '**/package.json' '**/package-lock.json' '**/yarn.lock' '**/pnpm-lock.yaml' '**/bun.lock*'
            '**/*.lock' '**/go.mod' '**/go.sum' '**/Cargo.toml' '**/pyproject.toml' '**/requirements*.txt'
            '**/Gemfile' '**/composer.json' '**/pom.xml' '**/build.gradle*'
            # auth and access control
            '**/auth/**' '**/*guard*' '**/security/**' '**/permissions/**')
fi

while IFS= read -r f; do
  for p in "${patterns[@]}"; do
    if path_matches "$f" "$p"; then reasons+=("touches $f ($p)"); break; fi
  done
done <<< "$files"

nfiles=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
nlines=$(git diff --numstat "$range" | awk '{a+=($1=="-"?0:$1)+($2=="-"?0:$2)} END{print a+0}')
max_files=$(size_limit "$root" files) max_lines=$(size_limit "$root" lines)
[ "$nfiles" -le "$max_files" ] || reasons+=("$nfiles files changed (limit $max_files)")
[ "$nlines" -le "$max_lines" ] || reasons+=("$nlines lines changed (limit $max_lines)")

if ! setup_out=$(ensure_setup "$root" 2>&1); then
  reasons+=("worktree setup (.claude/worktree-setup.sh) failed")
  verify="not run (setup failed)"
  failure_output "$(state_dir "$root")" "$setup_out" 40 >&2
elif vf=$(setup_file "$root" verify.sh); [ ! -x "$vf" ]; then
  reasons+=("repo has no .claude/verify.sh, so nothing verified it")
  verify="none"
elif out=$(bash "$(cd "$(dirname "$0")/../../hooks" && pwd)/run-limited.sh" "$vf" 2>&1); then
  verify="passed"
else
  reasons+=(".claude/verify.sh failed")
  verify="FAILED"
  failure_output "$(state_dir "$root")" "$out" 40 >&2
fi

if [ ${#reasons[@]} -eq 0 ]; then decision=routine; else decision=needs-human; fi

summary="### agent-loop
- Decision: **$decision**
- Base: $branch → $base
- Checks (.claude/verify.sh): $verify${rebase_note:+
- Base: ${rebase_note/CONFLICTS/conflicts, not rebased}}
- Size: $nfiles files, $nlines lines"
for r in ${reasons[@]+"${reasons[@]}"}; do summary+="
- Needs a human: $r"; done

echo "$summary"
[ "$dry" = 1 ] && exit 0

body=$( { [ -n "$body_file" ] && cat "$body_file"; echo; echo "$summary"; } )
# The branch may have been rebased since the last ship, so a force is allowed, but only over
# commits this clone has already taken in: --force-if-includes stops a plain `git fetch` from
# arming the lease and silently wiping fix-ups someone pushed to the PR branch.
if ! git push -q -u --force-with-lease --force-if-includes origin "$branch"; then
  echo "ship-pr: origin/$branch has commits this branch doesn't include (someone pushed fix-ups?)." >&2
  echo "ship-pr: rebase onto origin/$branch keeping their commits, then ship again." >&2
  exit 1
fi
# Older gh (2.66 at least) fails on a plain `gh pr view` and on every `gh pr edit`: both ask for the
# retired Projects (classic) field. So name the fields, and edit through the REST API.
if num=$(gh pr view "$branch" --json number -q .number 2>/dev/null); then
  gh api -X PATCH "repos/{owner}/{repo}/pulls/$num" -f body="$body" >/dev/null
else
  args=(--base "$base" --head "$branch" --body "$body")
  if [ -n "$title" ]; then args+=(--title "$title"); else args+=(--title "$(git log -1 --format=%s)"); fi
  gh pr create "${args[@]}" >/dev/null
fi
url=$(gh pr view "$branch" --json url -q .url)
num=${url##*/}

# If the repo has its own CI, its result is an independent second gate: wait for it.
ci_wait=${AGENT_LOOP_CI_WAIT:-1800} ci_poll=${AGENT_LOOP_CI_POLL:-20} ci_grace=${AGENT_LOOP_CI_GRACE:-90}
[ "$ci_poll" -ge 1 ] || ci_poll=1  # 0 would never advance the clock
[ "$ci_grace" -le "$ci_wait" ] || ci_grace=$ci_wait
if [ "$decision" = routine ] && [ "$ci_wait" -gt 0 ]; then
  waited=0 counts=
  while :; do
    counts=$(gh pr checks "$branch" --json bucket -q '[.[].bucket]|group_by(.)|map({(.[0]):length})|add // {}' 2>/dev/null || echo '{}')
    # GitHub lists checks one by one: a skipped or fast one can show up, done, before the real CI does.
    # So never settle before the grace period is over. Still no checks by then: the repo has no CI.
    if [ "$waited" -ge "$ci_grace" ] && ! printf '%s' "$counts" | grep -q '"pending"'; then break; fi
    if [ "$waited" -ge "$ci_wait" ]; then counts='{"timeout":1}'; break; fi
    sleep "$ci_poll"; waited=$(( waited + ci_poll ))
  done
  if printf '%s' "$counts" | grep -qE '"(fail|cancel|timeout)"'; then
    decision=needs-human
    gh pr comment "$branch" --body "agent-loop: CI did not pass ($counts), so this was not merged." >/dev/null
  fi
fi

# The repo may refuse the merge (method not allowed, required reviews, merge queue): hand it over.
if [ "$decision" = routine ]; then
  # In a linked worktree the base is checked out elsewhere, so gh can't switch to it and would
  # report a failed merge; delete the remote branch ourselves instead.
  in_worktree=0
  [ "$(git rev-parse --absolute-git-dir)" = "$(git rev-parse --path-format=absolute --git-common-dir)" ] || in_worktree=1
  if [ "$in_worktree" = 1 ]; then del=(); else del=(--delete-branch); fi
  if gh pr merge "$branch" "--$method" ${del[@]+"${del[@]}"}; then
    [ "$in_worktree" = 0 ] || git push -q origin --delete "$branch" 2>/dev/null || true
  elif [ "$(gh pr view "$branch" --json state -q .state 2>/dev/null)" = MERGED ]; then
    :  # merged after all (gh failed on a local step)
  else
    decision=needs-human
    gh pr comment "$branch" --body "agent-loop: the repo refused the $method merge, so a person needs to merge this." >/dev/null || true
  fi
fi

if [ "$decision" = routine ]; then
  echo "ship-pr: merged $url"
else
  gh label create needs-human --color D93F0B --description "agent-loop: a person must review" >/dev/null 2>&1 || true
  gh api "repos/{owner}/{repo}/issues/$num/labels" -f 'labels[]=needs-human' >/dev/null
  if [ -f "$(setup_file "$root" reviewers)" ]; then
    while IFS= read -r r; do
      case "$r" in */*) who="team_reviewers[]=${r#*/}" ;; *) who="reviewers[]=$r" ;; esac
      gh api "repos/{owner}/{repo}/pulls/$num/requested_reviewers" -f "$who" >/dev/null 2>&1 || true
    done < <(grep -vE '^[[:space:]]*(#|$)' "$(setup_file "$root" reviewers)" || true)
  fi
  echo "ship-pr: needs a human, not merged: $url"
fi
