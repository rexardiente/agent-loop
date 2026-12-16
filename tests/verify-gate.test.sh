#!/usr/bin/env bash
# Self-test for hooks/verify-gate.sh. Run: bash tests/verify-gate.test.sh
set -u
gate="$(cd "$(dirname "$0")/.." && pwd)/hooks/verify-gate.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cd "$t" && git init -q && git commit -q --allow-empty -m init
fail=0
run() { printf '{"session_id":"%s"}' "$1" | bash "$gate" >/dev/null 2>&1; echo $?; }
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want $3, got $2)"; fail=1; }; }

check "no verify.sh -> allow"           "$(run s1)" 0
mkdir .claude; printf '#!/bin/sh\n[ -f ok ]\n' > .claude/verify.sh; chmod +x .claude/verify.sh
check "failing checks -> block 1"       "$(run s1)" 2
check "failing checks -> block 2"       "$(run s1)" 2
check "failing checks -> block 3"       "$(run s1)" 2
check "retries exhausted -> allow"      "$(run s1)" 0
check "new session gets fresh retries"  "$(run s2)" 2
check "AGENT_LOOP_SKIP=1 -> allow"      "$(AGENT_LOOP_SKIP=1 run s3)" 0
log="$t.runs"; trap 'rm -rf "$t" "$log"' EXIT
printf '#!/bin/sh\necho run >> "%s"\n[ -f ok ]\n' "$log" > .claude/verify.sh
touch ok
check "passing checks -> allow"         "$(run s3)" 0
check "unchanged tree -> no rerun"      "$(run s3; wc -l < "$log" | tr -d ' ')" "0
1"
rm ok
check "file change invalidates cache"   "$(run s4)" 2
gl="$t/.git/agent-loop/log"
check "gate log: one line per run"      "$(cut -f2 "$gl" | tr '\n' ' ')" "fail fail fail exhausted fail pass fail "
check "gate log: session recorded"      "$(tail -1 "$gl" | cut -f4)" s4

# workspace: a folder of repos, not itself a repo (CLAUDE_PROJECT_DIR is how Claude Code tells hooks)
ws=$(mktemp -d); trap 'rm -rf "$t" "$ws"' EXIT; mkdir -p "$ws/notes"
for r in opted plain; do git init -q "$ws/$r"; git -C "$ws/$r" commit -q --allow-empty -m init; done
mkdir "$ws/opted/.claude"; printf '#!/bin/sh\n[ ! -f broken ]\n' > "$ws/opted/.claude/verify.sh"; chmod +x "$ws/opted/.claude/verify.sh"
wsrun() { printf '{"session_id":"%s","cwd":"/elsewhere"}' "$1" | CLAUDE_PROJECT_DIR="$ws" bash "$gate" 2>"$ws/notes/err" >"$ws/notes/out"; echo $?; }
check "workspace: nothing changed -> allow"    "$(wsrun w1)" 0
touch "$ws/plain/broken"
check "workspace: repo not opted in ignored"   "$(wsrun w1)" 0
touch "$ws/opted/broken"
check "workspace: opted repo failing -> block" "$(wsrun w1)" 2
check "workspace: names the failing repo"      "$(grep -c 'opted/.claude/verify.sh failed' "$ws/notes/err")" 1
wsrun w1 >/dev/null; wsrun w1 >/dev/null
check "workspace: retries exhausted -> allow"  "$(wsrun w1)" 0
check "workspace: says which repo"             "$(grep -c 'failing in opted' "$ws/notes/out")" 1
rm "$ws/opted/broken"
check "workspace: fixed -> allow"              "$(wsrun w2)" 0
check "workspace: cwd used without env"        "$(printf '{"session_id":"w3","cwd":"%s"}' "$ws" | bash "$gate" >/dev/null 2>&1; echo $?)" 0
touch "$ws/opted/broken"
check "workspace: cwd fallback still checks"   "$(cd /; printf '{"session_id":"w3","cwd":"%s"}' "$ws" | bash "$gate" >/dev/null 2>&1; echo $?)" 2
rm -f "$ws/opted/broken"
# a repo symlinked into the workspace from elsewhere
ext=$(mktemp -d); trap 'rm -rf "$t" "$ws" "$ext"' EXIT
git init -q "$ext/linked"; git -C "$ext/linked" commit -q --allow-empty -m init
mkdir "$ext/linked/.claude"; printf '#!/bin/sh\n[ ! -f broken ]\n' > "$ext/linked/.claude/verify.sh"; chmod +x "$ext/linked/.claude/verify.sh"
ln -s "$ext/linked" "$ws/via-link"
check "symlinked repo: passing -> allow"       "$(wsrun s1)" 0
touch "$ext/linked/broken"
check "symlinked repo: failing -> block"       "$(wsrun s1)" 2
check "symlinked repo: named by its link"      "$(grep -c 'via-link/.claude/verify.sh failed' "$ws/notes/err")" 1
mkdir -p "$ws/opted/sub"; ln -s "$ws/opted/sub" "$ws/sub-link"; rm "$ext/linked/broken"
check "link into a repo's subfolder skipped"   "$(wsrun s2; grep -c sub-link "$ws/notes/err")" "0
0"
# a workspace root that is itself a repo, with repos symlinked in
rw=$(mktemp -d); trap 'rm -rf "$t" "$ws" "$ext" "$rw"' EXIT
git init -q "$rw"; git -C "$rw" commit -q --allow-empty -m init; ln -s "$ext/linked" "$rw/linked"; mkdir "$rw/docs"
rwrun() { printf '{"session_id":"%s"}' "$1" | CLAUDE_PROJECT_DIR="$rw" bash "$gate" 2>"$ws/notes/err" >/dev/null; echo $?; }
touch "$ext/linked/broken"
check "repo root + linked repo: failing -> block" "$(rwrun r1)" 2
check "repo root + linked repo: named by link"    "$(grep -c 'linked/.claude/verify.sh failed' "$ws/notes/err")" 1
rm "$ext/linked/broken"
# work already in a repo when the session started isn't this session's to fix
base_=$(cd "$(dirname "$gate")" && pwd)/session-baseline.sh
touch "$ext/linked/broken"
printf '{"session_id":"b1"}' | CLAUDE_PROJECT_DIR="$rw" bash "$base_"
check "baseline: pre-existing failure not held"    "$(rwrun b1)" 0
track_="$(cd "$(dirname "$gate")" && pwd)/track-touched.py"
wrote() { printf '{"session_id":"%s","tool_name":"Write","tool_input":{"file_path":"%s"},"cwd":"%s"}' "$1" "$2" "$rw" | python3 "$track_"; }
echo more > "$ext/linked/new.txt"
check "baseline: changed but not touched -> allow" "$(rwrun b1)" 0
wrote b1 "$rw/linked/new.txt"
check "baseline: session touched it -> checked"    "$(rwrun b1)" 2
check "baseline: other sessions still checked"     "$(rwrun b2)" 2
printf '{"session_id":"b1"}' | CLAUDE_PROJECT_DIR="$rw" bash "$base_"   # resume/compaction: same session again
check "baseline: a later SessionStart can't bless it" "$(rwrun b1)" 2
# two sessions in one workspace: only the one that touched the repo is held to it
rm -f "$ext/linked/broken" "$ext/linked/new.txt"
for sx in A B; do printf '{"session_id":"%s"}' "$sx" | CLAUDE_PROJECT_DIR="$rw" bash "$base_"; done
touch "$ext/linked/broken"; wrote B "$rw/linked/broken"
check "two sessions: the toucher is blocked"       "$(rwrun B)" 2
check "two sessions: the other one is not"         "$(rwrun A)" 0
rm -f "$ext/linked/broken"
# the session's own repo is never scoped: a single-repo session is checked even without tracking
sr=$(mktemp -d); git init -q "$sr"; git -C "$sr" commit -q --allow-empty -m init
mkdir "$sr/.claude"; printf '#!/bin/sh\n[ ! -f broken ]\n' > "$sr/.claude/verify.sh"; chmod +x "$sr/.claude/verify.sh"
printf '{"session_id":"o1"}' | CLAUDE_PROJECT_DIR="$sr" bash "$base_"; touch "$sr/broken"
check "own repo: untracked change still checked"   "$(printf '{"session_id":"o1"}' | CLAUDE_PROJECT_DIR="$sr" bash "$gate" >/dev/null 2>&1; echo $?)" 2
# a repo outside the workspace that the session touched (a worktree elsewhere) is checked too
export AGENT_LOOP_STATE="$ws/notes/reg"; mkdir -p "$AGENT_LOOP_STATE"; echo "$sr" > "$AGENT_LOOP_STATE/w9"
check "registry: outside repo checked"             "$(printf '{"session_id":"w9"}' | CLAUDE_PROJECT_DIR="$ws" bash "$gate" 2>"$ws/notes/err" >/dev/null; echo $?)" 2
check "registry: names it"                         "$(grep -c "$(basename "$sr")/.claude/verify.sh failed" "$ws/notes/err")" 1
chmod -x "$sr/.claude/verify.sh"
check "chmod -x verify.sh: gate still runs"         "$(printf '{"session_id":"x1"}' | CLAUDE_PROJECT_DIR="$sr" bash "$gate" >/dev/null 2>&1; echo $?)" 2
unset AGENT_LOOP_STATE; rm -rf "$sr"
# the agent is pointed at send-feedback only on its last attempt
cd "$t"; hint() { printf '{"session_id":"h"}' | AGENT_LOOP_MAX_RETRIES=2 bash "$gate" 2>&1 | grep -c send-feedback; }
check "feedback hint: not before the last attempt" "$(hint)" 0
check "feedback hint: on the last attempt"         "$(hint)" 1
# a cause above the last 80 lines is still shown; passing lines that mention errors aren't
printf '#!/bin/sh\necho "src/a.ts: error TS2322"\necho "✓ handles error"\ni=0; while [ $i -lt 100 ]; do echo "fine $i"; i=$((i+1)); done\nexit 1\n' > .claude/verify.sh
out=$(printf '{"session_id":"long"}' | bash "$gate" 2>&1)
check "long output: early cause shown"     "$(printf '%s\n' "$out" | grep -c '  1: src/a.ts: error TS2322')" 1
check "long output: passing lines skipped" "$(printf '%s\n' "$out" | grep -c 'handles error')" 0
exit $fail
