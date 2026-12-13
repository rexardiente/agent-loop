#!/usr/bin/env bash
# Self-test for worktree sessions: exclude entry, busy-checkout warning, per-worktree setup.
# Run: bash tests/worktree.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
baseline="$here/hooks/session-baseline.sh" gate="$here/hooks/verify-gate.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export TMPDIR="$t" AGENT_LOOP_STATE="$t/reg"
r="$t/repo"; git init -q "$r"; git -C "$r" checkout -q -b main
mkdir "$r/.claude"; printf '#!/bin/sh\n[ -f .ready ] || { echo "not set up"; exit 1; }\n[ ! -f broken ]\n' > "$r/.claude/verify.sh"
cat > "$r/.claude/worktree-setup.sh" <<'S'
echo "$AGENT_LOOP_MAIN_CHECKOUT" > .main-was
[ ! -f "$AGENT_LOOP_MAIN_CHECKOUT/.setup-fails" ] || exit 1
touch .ready; echo run >> "$AGENT_LOOP_MAIN_CHECKOUT/.setup-count"
S
printf '.ready\n.main-was\n.setup-count\n.setup-fails\n' > "$r/.gitignore"
git -C "$r" add -A; git -C "$r" commit -qm init
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
start() { printf '{"session_id":"%s"}' "$1" | CLAUDE_PROJECT_DIR="$2" bash "$baseline"; }
stop()  { printf '{"session_id":"%s"}' "$1" | CLAUDE_PROJECT_DIR="$2" bash "$gate" 2>"$t/err" >/dev/null; echo $?; }
ex="$(git -C "$r" rev-parse --git-common-dir)/info/exclude"; ex="$r/$ex"; [ -f "$ex" ] || ex="$(git -C "$r" rev-parse --path-format=absolute --git-common-dir)/info/exclude"

# exclude entry, once
start aaaaaaaa-1 "$r" >/dev/null; start bbbbbbbb-1 "$r" >/dev/null 2>&1
check "worktrees excluded from status"   "$(grep -cx '.claude/worktrees/' "$ex")" 1
mkdir -p "$r/.claude/worktrees/x"; touch "$r/.claude/worktrees/x/f"
check "main checkout stays clean"        "$(git -C "$r" status --porcelain | wc -l | tr -d ' ')" 0

# busy-checkout warning
out=$(start cccccccc-1 "$r")
check "warns about other active session" "$(printf '%s' "$out" | grep -c 'claude -w')" 1
check "names the other session"          "$(printf '%s' "$out" | grep -c 'aaaaaaaa')" 1
check "never names itself"               "$(printf '%s' "$out" | grep -c 'cccccccc')" 0
find "$(git -C "$r" rev-parse --absolute-git-dir)/agent-loop" -name '*-*' -exec touch -t 202001010000 {} +
check "old sessions don't count"         "$(start dddddddd-1 "$r" | grep -c 'claude -w')" 0

# a linked worktree: setup runs once, from the worktree, pointed at the main checkout
git -C "$r" worktree add -q "$r/.claude/worktrees/w1" -b w1
w="$r/.claude/worktrees/w1"
start eeeeeeee-1 "$w" >/dev/null; echo a > "$w/a.txt"
check "worktree passes after setup"      "$(stop eeeeeeee-1 "$w")" 0
check "setup saw the main checkout"      "$(cat "$w/.main-was")" "$(cd "$r" && pwd -P)"
touch "$w/x.txt"
check "second check: setup not rerun"    "$(stop eeeeeeee-1 "$w"; wc -l < "$r/.setup-count" | tr -d ' ')" "0
1"
touch "$w/broken"
check "worktree failure blocks"          "$(stop eeeeeeee-1 "$w")" 2
# failing setup blocks with a clear message
git -C "$r" worktree add -q "$r/.claude/worktrees/w2" -b w2; touch "$r/.setup-fails"
w2="$r/.claude/worktrees/w2"; start ffffffff-1 "$w2" >/dev/null; touch "$w2/y.txt"
check "failing setup blocks"             "$(stop ffffffff-1 "$w2")" 2
check "says setup failed"                "$(grep -c 'worktree setup' "$t/err")" 1
check "main checkout never set up"       "$([ -f "$r/.ready" ] && echo yes || echo no)" no
exit $fail
