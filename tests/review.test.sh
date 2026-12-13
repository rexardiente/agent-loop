#!/usr/bin/env bash
# Self-test for hooks/rebaseline.py: a reviewer isn't held to a teammate's failing branch, but a
# session stays held to its own work. Runs the real hook sequence: SessionStart, PreToolUse
# (track-touched), the command, PostToolUse (rebaseline), Stop (verify-gate).
# Run: bash tests/review.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
H="$here/hooks"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export TMPDIR="$t" AGENT_LOOP_STATE="$t/reg"
git init -q --bare "$t/origin.git"
git clone -q "$t/origin.git" "$t/me" 2>/dev/null; cd "$t/me"
git config user.email me@example.com; git config user.name Me; git checkout -q -b main
mkdir .claude; printf '#!/bin/sh\n[ ! -f broken ] || { echo "broken file present"; exit 1; }\n' > .claude/verify.sh; chmod +x .claude/verify.sh
echo a > a.txt; git add -A; git commit -qm init; git push -q -u origin main; git remote set-head origin main
git clone -q "$t/origin.git" "$t/mate" 2>/dev/null
mate() { ( cd "$t/mate" && git config user.email mate@example.com && git config user.name Mate && eval "$1" ) >/dev/null 2>&1; }
mate 'git checkout -q -b pr-broken origin/main && echo x > broken && git add -A && git commit -qm "mate: broken" && git push -q origin pr-broken'
mate 'git checkout -q -b pr-good origin/main && echo g > good.txt && git add -A && git commit -qm "mate: good" && git push -q origin pr-good'
git fetch -q origin
fail=0 n=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
new_session() { n=$((n+1)); sid=$(printf '%08d-0000-4000-8000-%012d' "$n" "$n")
  printf '{"session_id":"%s"}' "$sid" | CLAUDE_PROJECT_DIR="$t/me" bash "$H/session-baseline.sh" >/dev/null; }
run() { # a Bash tool call, with the hooks around it
  local j; j=$(CMD=$1 SID=$sid CWD=$PWD python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID"],"tool_name":"Bash","tool_input":{"command":os.environ["CMD"]},"cwd":os.environ["CWD"]}))')
  printf '%s' "$j" | CLAUDE_PROJECT_DIR="$t/me" python3 "$H/track-touched.py"
  eval "$1" >/dev/null 2>&1
  printf '%s' "$j" | CLAUDE_PROJECT_DIR="$t/me" python3 "$H/rebaseline.py"; }
stop() { printf '{"session_id":"%s"}' "$sid" | CLAUDE_PROJECT_DIR="$t/me" bash "$H/verify-gate.sh" >/dev/null 2>&1; echo $?; }
reset_me() { git checkout -q -f main; git reset -q --hard origin/main; git clean -qfd; }

new_session; run 'git checkout -q pr-broken'
check "review: teammate's failing PR doesn't block"   "$(stop)" 0
reset_me; new_session; run 'gh_like=1; git checkout -q -b review origin/pr-broken'
check "review: tracking-branch checkout too"           "$(stop)" 0
reset_me; new_session; run 'git checkout -q pr-good'; run 'touch broken'
check "review: the reviewer's own breakage blocks"     "$(stop)" 2
reset_me; new_session; run 'touch broken'; run 'git checkout -q pr-good'
check "dirty tree carried over: not blessed"           "$(stop)" 2
reset_me; new_session; run 'git checkout -q -b feat && touch broken && git add -A && git commit -qm mine && git push -q -u origin feat'
check "own commit + push in one go: not blessed"       "$(stop)" 2
reset_me; git push -q origin --delete feat 2>/dev/null; git branch -qD feat
new_session; run 'touch broken && git add -A && git commit -qm "local only"'
check "own local commit: not blessed"                  "$(stop)" 2
reset_me
mate 'git checkout -q main && git pull -q origin main && echo y > broken && git add -A && git commit -qm "mate breaks main" && git push -q origin main'
new_session; run 'git pull -q origin main'
check "pulling a teammate's broken main: not held"     "$(stop)" 0
run 'echo more >> a.txt'
check "...but a later own edit is checked"             "$(stop)" 2
git checkout -q a.txt; mate 'git rm -q broken && git commit -qm unbreak && git push -q origin main'; git pull -q origin main
new_session; run "git worktree add -q $t/rev origin/pr-broken"
check "review in a new worktree: baseline written"     "$([ -s "$(git -C "$t/rev" rev-parse --absolute-git-dir)/agent-loop/baseline-$sid" ] && echo yes)" yes
check "review in a new worktree: doesn't block"        "$(stop)" 0
git worktree remove --force "$t/rev"
# identity from the environment (CI, bots): config says me@, commits say bot@
reset_me; new_session
export GIT_COMMITTER_EMAIL=bot@example.com GIT_AUTHOR_EMAIL=bot@example.com GIT_COMMITTER_NAME=Bot GIT_AUTHOR_NAME=Bot
run 'git checkout -q -b feat2 && touch broken && git add -A && git commit -qm bot && git push -q -u origin feat2'
check "env identity: own commit + push not blessed"    "$(stop)" 2
unset GIT_COMMITTER_EMAIL GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_AUTHOR_NAME
reset_me; git push -q origin --delete feat2 2>/dev/null; git branch -qD feat2
# the gate catches up on a move no PostToolUse hook saw (e.g. `checkout && failing tests`)
new_session; git checkout -q pr-broken
check "gate catch-up: unseen checkout of a PR"         "$(stop)" 0
reset_me; new_session; touch broken; git add -A; git commit -qm "local, unseen"
check "gate catch-up: unseen own commit still held"    "$(stop)" 2
reset_me
# GitHub-style PR ref without a branch (fork or merged PR fetched by gh)
mate 'git checkout -q -b fork origin/main && echo z > broken && git add -A && git commit -qm "fork: broken" && git push -q origin HEAD:refs/pull/1/head'
new_session; run 'git fetch -q origin refs/pull/1/head:pr-1 && git checkout -q pr-1'
check "refs/pull PR: review doesn't block"             "$(stop)" 0
exit $fail
