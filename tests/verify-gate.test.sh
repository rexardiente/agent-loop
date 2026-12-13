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
exit $fail
