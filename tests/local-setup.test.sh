#!/usr/bin/env bash
# Self-test for local-only setups (git-ignored .claude/): worktrees use the main checkout's files,
# a registered setup stays opted in and protected, and session start warns about missing files.
# Run: bash tests/local-setup.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
guard="$here/hooks/push-guard.py" gate="$here/hooks/verify-gate.sh" base="$here/hooks/session-baseline.sh"
prove="$here/skills/onboard-repo/prove.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export AGENT_LOOP_STATE="$t/reg"
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
git init -q --bare "$t/origin.git"; git clone -q "$t/origin.git" "$t/r" 2>/dev/null; cd "$t/r"; git checkout -q -b main
echo .claude/ > .gitignore; mkdir -p src/pay; echo a > src/a.js; echo p > src/pay/p.js; git add -A; git commit -qm init; git push -q origin main; git remote set-head origin main
mkdir .claude; printf '#!/bin/sh\n! grep -rq BROKEN src\n' > .claude/verify.sh; chmod +x .claude/verify.sh
echo development > .claude/ship-base; printf 'src/pay/**\n' > .claude/risky-paths
check "setup is ignored, tree clean"     "$(git status --porcelain)" ""
g() { # tool_input-json [cwd] [env assignment] -> guard exit
  printf '%s' "$1" | CWD="${2:-$t/r}" python3 -c 'import json,sys,os; print(json.dumps({"tool_input":json.load(sys.stdin),"cwd":os.environ["CWD"]}))' \
    | env ${3:-X=1} python3 "$guard" 2>/dev/null; echo $?; }
c() { python3 -c 'import json,sys; print(json.dumps({"command":sys.argv[1]}))' "$1"; }

# Worktrees use the main checkout's setup
git worktree add -q "$t/wt" -b feat
check "worktree: guard knows ship-base"  "$(g "$(c 'git push origin development')" "$t/wt")" 2
echo BROKEN > "$t/wt/src/b.js"
check "worktree: gate runs main's checks" "$(printf '{"session_id":"w1","cwd":"%s"}' "$t/wt" | bash "$gate" >/dev/null 2>&1; echo $?)" 2
rm "$t/wt/src/b.js"

# Before registering: an agent may still change the draft (onboarding)
check "unregistered: rm allowed"         "$(g "$(c 'rm .claude/risky-paths')")" 0
mkdir -p "$t/p/src"; echo BROKEN > "$t/p/src/bad.js"
out=$(bash "$prove" --register . 2>&1)
check "register needs probes"            "$(echo "$out" | grep -c 'NOT REGISTERED')" 1
out=$(bash "$prove" --register --probe bad="$t/p" . 2>&1)
check "register after full proof"        "$(echo "$out" | grep -c '^REGISTERED')" 1
check "marker lists the files"           "$(tr '\n' ' ' < .git/agent-loop/setup)" "verify.sh risky-paths ship-base "

# Registered: protected from agents
check "rm verify.sh blocked"             "$(g "$(c 'rm .claude/verify.sh')")" 2
check "mv away blocked"                  "$(g "$(c 'mv .claude/verify.sh /tmp/x')")" 2
check "overwrite by redirect blocked"    "$(g "$(c 'echo exit 0 > .claude/verify.sh')")" 2
check "sed -i blocked"                   "$(g "$(c "sed -i '' s/x/y/ .claude/risky-paths")")" 2
check "chmod -x blocked"                 "$(g "$(c 'chmod -x .claude/verify.sh')")" 2
check "git clean -fdX blocked"           "$(g "$(c 'git clean -fdX')")" 2
check "git clean -fd allowed"            "$(g "$(c 'git clean -fd')")" 0
check "Edit tool blocked"                "$(g "{\"file_path\":\"$t/r/.claude/risky-paths\",\"old_string\":\"a\",\"new_string\":\"b\"}")" 2
check "Write in worktree blocked"        "$(g "{\"file_path\":\"$t/wt/.claude/verify.sh\",\"content\":\"exit 0\"}" "$t/wt")" 2
check "editing the marker blocked"       "$(g "$(c 'rm .git/agent-loop/setup')")" 2
check "running checks allowed"          "$(g "$(c 'bash .claude/verify.sh 2>&1 | tail -5')")" 0
check "reading allowed"                  "$(g "$(c 'cat .claude/risky-paths')")" 0
check "ordinary edit allowed"            "$(g "{\"file_path\":\"$t/r/src/a.js\",\"old_string\":\"a\",\"new_string\":\"b\"}")" 0
check "rm -rf .claude blocked"           "$(g "$(c 'rm -rf .claude')")" 2
check "mv .claude away blocked"          "$(g "$(c 'mv .claude /tmp/x')")" 2
check "rm .claude/* blocked"             "$(g "$(c 'rm -f .claude/*')")" 2
check "rm a worktree folder allowed"     "$(g "$(c 'rm -rf .claude/worktrees/foo')")" 0
check "checks piped to tee allowed"      "$(g "$(c 'bash .claude/verify.sh 2>&1 | tee out.log')")" 0
check "checks then checkout allowed"     "$(g "$(c 'bash .claude/verify.sh && git checkout main')")" 0
check "agent naming the switch blocked"  "$(g "$(c 'AGENT_LOOP_ALLOW_SETUP=1 rm .claude/verify.sh')")" 2
check "person's switch allows it"        "$(g "$(c 'rm .claude/risky-paths')" "$t/r" AGENT_LOOP_ALLOW_SETUP=1)" 0

# The proof runs the main checkout's scripts from the worktree, like the gate: a verify.sh that
# finds the repo from its own path checks the main checkout and misses the probe.
cp .claude/verify.sh "$t/good-verify"
printf '#!/bin/sh\ncd "$(dirname "$0")/.." && ! grep -rq BROKEN src\n' > .claude/verify.sh
out=$(AGENT_LOOP_ALLOW_SETUP=1 bash "$prove" --probe bad="$t/p" . 2>&1)
check "self-locating verify.sh: NOT caught" "$(echo "$out" | grep -c 'probe bad was NOT caught')" 1
cp "$t/good-verify" .claude/verify.sh
# The proof checks the default branch, not the feature branch the main checkout is on.
git checkout -q -b wip; echo BROKEN > src/wip.js; git add -A; git commit -qm wip
out=$(bash "$prove" --probe bad="$t/p" . 2>&1); rc=$?
check "proves origin/HEAD, not the branch"  "$rc" 0
git checkout -q main

# Deleted anyway (by a person or a cleanup): guards stay on, session start warns
rm .claude/verify.sh
check "guard still on after deletion"    "$(g "$(c 'git push origin main')")" 2
w=$(printf '{"session_id":"s9","cwd":"%s"}' "$t/r" | bash "$base" 2>/dev/null)
check "session start warns"              "$(echo "$w" | grep -c '.claude/verify.sh is missing')" 1
exit $fail
