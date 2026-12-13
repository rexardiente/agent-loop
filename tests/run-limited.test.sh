#!/usr/bin/env bash
# Self-test for hooks/run-limited.sh. Run: bash tests/run-limited.test.sh
set -u
rl="$(cd "$(dirname "$0")/.." && pwd)/hooks/run-limited.sh"
export TMPDIR=$(mktemp -d); trap 'rm -rf "$TMPDIR"' EXIT
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }

check "exports CPU cap >= 1"  "$(bash "$rl" sh -c '[ "$AGENT_LOOP_CPUS" -ge 1 ] && echo y')" y
check "heap cap <= 4096"      "$(bash "$rl" sh -c '[ "$AGENT_LOOP_HEAP_MB" -le 4096 ] && echo y')" y
base=$(ps -o nice= -p $$ | tr -d " "); want=$(( base + 10 > 19 ? 19 : base + 10 ))
check "runs at low priority"  "$(bash "$rl" sh -c 'ps -o nice= -p $$ | tr -d " "')" "$want"
check "passes exit code"      "$(bash "$rl" sh -c 'exit 3'; echo $?)" 3
# two runs at once must not overlap
log="$TMPDIR/log"
bash "$rl" sh -c "echo start >> $log; sleep 2; echo end >> $log" 2>/dev/null &
sleep 0.5
bash "$rl" sh -c "echo start >> $log; echo end >> $log" 2>/dev/null
wait
check "second run queued"     "$(tr '\n' ' ' < "$log")" "start end start end "
# a lock left by a dead process is taken over
mkdir "$TMPDIR/agent-loop-run.lock"; echo 999999 > "$TMPDIR/agent-loop-run.lock/pid"
check "stale lock recovered"  "$(bash "$rl" echo ran 2>/dev/null)" ran
check "lock released"         "$([ -d "$TMPDIR/agent-loop-run.lock" ] && echo held || echo free)" free
exit $fail
