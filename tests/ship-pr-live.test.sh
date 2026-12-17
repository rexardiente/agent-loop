#!/usr/bin/env bash
# End-to-end test of ship-pr's non-dry path with a fake `gh` (no GitHub).
# Run: bash tests/ship-pr-live.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
ship="$here/skills/ship-pr/ship-pr.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export TMPDIR="$t" AGENT_LOOP_CI_POLL=1 AGENT_LOOP_CI_GRACE=2
mkdir "$t/bin"
# Fake gh: PR exists after create; `pr checks` replays $t/checks (one JSON per line, last repeats).
cat > "$t/bin/gh" <<'GH'
#!/usr/bin/env bash
log="$FAKE/calls"; echo "$*" >> "$log"
case "$1 $2" in
  "pr edit")   exit 1 ;;  # what gh 2.66 does, and so does a plain `pr view`
  "pr view")   [ -f "$FAKE/pr" ] || exit 1; case "$*" in *--json*) ;; *) exit 1 ;; esac
               case "$*" in *"--json number"*) echo 1; exit 0 ;; esac; [ "${3:-}" = "--json" ] || [ "${4:-}" = "--json" ] && echo "https://example/pr/1"; exit 0 ;;
  "pr create") [ ! -f "$FAKE/pr" ] || { echo "already exists" >&2; exit 1; }; touch "$FAKE/pr" ;;
  "pr checks") n=$(cat "$FAKE/n" 2>/dev/null || echo 0); echo $((n+1)) > "$FAKE/n"
               line=$(sed -n "$((n+1))p" "$FAKE/checks"); [ -n "$line" ] || line=$(tail -1 "$FAKE/checks"); echo "$line" ;;
esac
exit 0
GH
chmod +x "$t/bin/gh"; export PATH="$t/bin:$PATH" FAKE="$t/fake"
git init -q --bare "$t/origin.git"; git clone -q "$t/origin.git" "$t/w" 2>/dev/null; cd "$t/w"
git checkout -q -b main; mkdir .claude src; printf '#!/bin/sh\nexit 0\n' > .claude/verify.sh; chmod +x .claude/verify.sh
echo a > src/a.js; git add -A; git commit -qm init; git push -q origin main
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
run() { # name, checks-sequence, change, expected merged?(yes/no), expected label?(yes/no)
  rm -rf "$FAKE"; mkdir -p "$FAKE"; printf '%s\n' $2 > "$FAKE/checks"
  git checkout -q main; git branch -qD feat 2>/dev/null; git checkout -q -b feat
  git push -q origin --delete feat 2>/dev/null  # a real merge deletes it; the fake gh doesn't
  eval "$3"; git add -A; git commit -qm "$1"
  bash "$ship" --base main --title "$1" >/dev/null 2>&1; local rc=$?
  check "$1: exits 0"   "$rc" 0
  check "$1: merged"    "$(grep -q '^pr merge' "$FAKE/calls" && echo yes || echo no)" "$4"
  check "$1: labelled"  "$(grep -q 'labels\[\]=needs-human' "$FAKE/calls" && echo yes || echo no)" "$5"
}
run "CI registers late, then passes" '{} {} {"pending":2} {"pass":2}' "echo b >> src/a.js" yes no
run "CI fails"                       '{} {"pending":1} {"fail":1,"pass":1}' "echo c >> src/a.js" no yes
run "slow CI behind a skipped check, fails" '{"skipping":1} {"skipping":1} {"skipping":1,"pending":1} {"skipping":1,"fail":1}' "echo s >> src/a.js" no yes
run "slow CI behind a fast check, fails"    '{"pass":1} {"pass":1} {"pass":1,"pending":1} {"pass":1,"fail":1}' "echo f >> src/a.js" no yes
run "only a skipped check"           '{"skipping":1}' "echo o >> src/a.js" yes no
run "repo has no CI"                 '{}' "echo d >> src/a.js" yes no
run "risky change never merges"      '{"pass":1}' "mkdir -p infra; echo x > infra/x.tf" no yes
# a re-ship must not wipe fix-ups someone pushed to the PR branch, even after a plain fetch
rm -rf "$FAKE"; mkdir -p "$FAKE"; echo '{"pending":1}' > "$FAKE/checks"
git checkout -q main; git branch -qD feat 2>/dev/null; git push -q origin --delete feat 2>/dev/null
git checkout -q -b feat; echo y >> src/a.js; git commit -qam agent1
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1
git clone -q "$t/origin.git" "$t/human" 2>/dev/null
( cd "$t/human" && git checkout -q feat && echo fix >> src/a.js && git commit -qam human-fix && git push -q origin feat )
human=$(git -C "$t/human" rev-parse HEAD)
git fetch -q origin                      # arms a plain --force-with-lease
git commit -q --amend -m agent1-amended  # agent rewrites without the human commit
out=$(AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main 2>&1); rc=$?
check "reship over fix-up: refused"      "$rc" 1
check "reship over fix-up: says why"     "$(printf '%s' "$out" | grep -c "doesn't include")" 1
check "reship over fix-up: fix-up kept"  "$(git ls-remote "$t/origin.git" refs/heads/feat | cut -f1)" "$human"
git rebase -q origin/feat >/dev/null 2>&1 || { git checkout -q --theirs src/a.js; git add src/a.js; GIT_EDITOR=true git rebase --continue >/dev/null 2>&1; }
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1
check "reship after rebase: pushed"      "$(git ls-remote "$t/origin.git" refs/heads/feat | cut -f1)" "$(git rev-parse HEAD)"
check "reship after rebase: keeps fix-up" "$(git merge-base --is-ancestor "$human" HEAD && echo yes)" yes
# re-ship after main moved and the branch was rebased onto it (the PR #16 case)
rm -rf "$FAKE"; mkdir -p "$FAKE"; echo '{}' > "$FAKE/checks"
git checkout -q main; git branch -qD feat 2>/dev/null; git push -q origin --delete feat 2>/dev/null
git checkout -q -b feat; echo r >> src/a.js; git commit -qam rebase-case
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1
( cd "$t/human" && git checkout -q main && git pull -q && echo m > src/m.js && git add -A && git commit -qm main-moves && git push -q origin main )
git fetch -q origin; git rebase -q origin/main
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1; check "reship after main moved: exits 0" "$?" 0
check "reship after main moved: pushed" "$(git ls-remote "$t/origin.git" refs/heads/feat | cut -f1)" "$(git rev-parse HEAD)"
# a bad merge method is refused before anything is pushed or opened
rm -rf "$FAKE"; mkdir -p "$FAKE"; echo '{"pass":1}' > "$FAKE/checks"
git checkout -q main; git branch -qD feat 2>/dev/null; git push -q origin --delete feat 2>/dev/null; git checkout -q -b feat; echo z >> src/a.js; git commit -qam z
AGENT_LOOP_MERGE_METHOD=fast bash "$ship" --base main >/dev/null 2>&1; check "bad merge method: exit 64" "$?" 64
check "bad merge method: no PR opened" "$(grep -c '^pr create' "$FAKE/calls" 2>/dev/null || echo 0)" 0
# parallel sessions: main moved since the branch started
fresh() { rm -rf "$FAKE"; mkdir -p "$FAKE"; echo '{}' > "$FAKE/checks"
  git checkout -q main; git pull -q origin main 2>/dev/null; git branch -qD feat 2>/dev/null; git push -q origin --delete feat 2>/dev/null
  git checkout -q -b feat; }
moves_main() { ( cd "$t/human" && git checkout -q main && git pull -q origin main && eval "$1" && git commit -qam "$2" && git push -q origin main ); }
fresh; echo p1 > src/p1.js; git add -A; git commit -qm p1
moves_main 'echo other > src/other.js && git add -A' other-session
out=$(bash "$ship" --base main --dry-run 2>&1); check "dry run: notes it would rebase" "$(printf '%s' "$out" | grep -c 'a real run rebases first')" 1
check "dry run: branch untouched" "$(git merge-base --is-ancestor origin/main HEAD && echo rebased || echo untouched)" untouched
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1; check "behind main: ships" "$?" 0
check "behind main: rebased first"   "$(git merge-base --is-ancestor origin/main HEAD && echo yes)" yes
check "behind main: merged"          "$(grep -c '^pr merge' "$FAKE/calls")" 1
fresh; echo mine > src/a.js; git commit -qam mine
moves_main 'echo theirs > src/a.js' theirs
before=$(git rev-parse HEAD)
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1; check "conflict: exits 0" "$?" 0
check "conflict: not merged"         "$(grep -c '^pr merge' "$FAKE/calls")" 0
check "conflict: needs-human"        "$(grep -c 'labels\[\]=needs-human' "$FAKE/calls")" 1
check "conflict: branch left as is"  "$(git rev-parse HEAD)" "$before"
check "conflict: no rebase in progress" "$([ -d "$(git rev-parse --git-dir)/rebase-merge" ] && echo yes || echo no)" no
# merging from a linked worktree (claude -w): no local branch switching, remote branch deleted
fresh; git checkout -q main
git worktree add -q "$t/wt" -b wt-feat; ( cd "$t/wt" && echo w > src/w.js && git add -A && git commit -qm w )
( cd "$t/wt" && AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1 ); check "worktree: exits 0" "$?" 0
check "worktree: merged without --delete-branch" "$(grep '^pr merge' "$FAKE/calls" | grep -c -- '--delete-branch')" 0
check "worktree: merged"             "$(grep -c '^pr merge' "$FAKE/calls")" 1
check "worktree: remote branch deleted" "$(git ls-remote "$t/origin.git" refs/heads/wt-feat | wc -l | tr -d ' ')" 0
git worktree remove --force "$t/wt"
# an existing PR is updated, not created again
fresh; echo e1 > src/e.js; git add -A; git commit -qm e1; touch "$FAKE/pr"
printf 'me\norg/team\n' > .claude/reviewers; git add -A; git commit -qm reviewers   # .claude/ is risky: needs-human
AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main >/dev/null 2>&1; check "existing PR: exits 0" "$?" 0
check "existing PR: not created again" "$(grep -c '^pr create' "$FAKE/calls")" 0
check "existing PR: body updated"      "$(grep -c '^api -X PATCH repos/{owner}/{repo}/pulls/1 -f body=' "$FAKE/calls")" 1
check "existing PR: labelled"          "$(grep -c 'issues/1/labels -f labels\[\]=needs-human' "$FAKE/calls")" 1
check "reviewers: person and team"     "$(grep -cE 'requested_reviewers -f (reviewers\[\]=me|team_reviewers\[\]=team)$' "$FAKE/calls")" 2
# a failure above a long passing tail is still shown, with the full output kept
fresh
printf '#!/bin/sh\necho "baseline: 4 NEW lint problem(s)"\ni=0; while [ $i -lt 30000 ]; do echo "error line $i"; i=$((i+1)); done\ni=0; while [ $i -lt 60 ]; do echo "ok $i"; i=$((i+1)); done\nexit 1\n' > .claude/verify.sh
git add -A; git commit -qm failing
out=$(AGENT_LOOP_CI_WAIT=0 bash "$ship" --base main 2>&1); check "failed checks: still hands over" "$?" 0
check "failed checks: early cause shown"  "$(printf '%s\n' "$out" | grep -c '  1: baseline: 4 NEW')" 1
check "failed checks: causes are capped"  "$(printf '%s\n' "$out" | grep -c 'error line')" 19
f=$(printf '%s\n' "$out" | sed -n 's/^Full output: //p')
check "failed checks: full output saved"  "$(wc -l < "$f" | tr -d ' ')" 30061
exit $fail
