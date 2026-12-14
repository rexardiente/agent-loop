#!/usr/bin/env bash
# Self-test for skills/tune-repo/history.py with a fixture gate log and a fake gh.
# Run: bash tests/tune.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
hist="$here/skills/tune-repo/history.py"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
git init -q "$t/r"; git -C "$t/r" commit -q --allow-empty -m init
now=$(date +%s); old=$((now - 90*86400)); s=$'\t'
mkdir -p "$t/r/.git/agent-loop" "$t/r/.git/worktrees/w1/agent-loop"
{ echo "$now${s}fail${s}40${s}A${s}fp1${s}FAIL src/x.test.ts > adds"
  echo "$now${s}pass${s}30${s}A${s}fp2${s}"
  echo "$now${s}fail${s}35${s}B${s}fp3${s}FAIL src/flaky.test.ts"
  echo "$now${s}pass${s}33${s}B${s}fp3${s}"
  echo "$old${s}fail${s}9${s}OLD${s}fp9${s}too old"; } > "$t/r/.git/agent-loop/log"
echo "$now${s}exhausted${s}50${s}C${s}fp4${s}error TS2322" > "$t/r/.git/worktrees/w1/agent-loop/log"
created=$(date -u -r $((now-3600)) +%Y-%m-%dT%H:%M:%SZ); later=$(date -u -r $((now-60)) +%Y-%m-%dT%H:%M:%SZ)
mkdir "$t/bin"; cat > "$t/bin/gh" <<GH
#!/bin/sh
cat <<'JSON'
[{"number":3,"state":"MERGED","createdAt":"$created","url":"u3","body":"x\n### agent-loop\n- Decision: **needs-human**\n- Needs a human: 900 lines changed (limit 400)","commits":[{"authoredDate":"$created","committedDate":"$later"}]},
 {"number":2,"state":"MERGED","createdAt":"$created","url":"u2","body":"### agent-loop\n- Decision: **needs-human**\n- Needs a human: touches src/pay/a.ts (src/pay/**)\n- Needs a human: touches src/pay/b.ts (src/pay/**)","commits":[{"committedDate":"$created"},{"authoredDate":"$later","committedDate":"$later"}]},
 {"number":1,"state":"CLOSED","createdAt":"$created","url":"u1","body":"### agent-loop\n- Decision: **routine**","commits":[]},
 {"number":4,"state":"MERGED","createdAt":"$created","url":"u4","body":"a person's PR","commits":[]}]
JSON
GH
chmod +x "$t/bin/gh"
j=$(cd "$t/r" && PATH="$t/bin:$PATH" python3 "$hist" .)
q() { printf '%s' "$j" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
check "gate: runs in window (main + worktree)" "$(q 'd["gate"]["runs"]')" 5
check "gate: results"                    "$(q 'sorted(d["gate"]["results"].items())')" "[('exhausted', 1), ('fail', 2), ('pass', 2)]"
check "gate: flaky fingerprint"          "$(q 'd["gate"]["flaky_fingerprints"]')" 1
check "gate: sessions blocked"           "$(q 'd["gate"]["sessions_blocked"]')" 3
check "gate: gave up"                    "$(q 'd["gate"]["sessions_gave_up"]')" 1
check "prs: only agent PRs"              "$(q 'd["pull_requests"]["shipped"]')" 3
check "prs: merged as shipped"           "$(q 'd["pull_requests"]["merged_as_shipped"]')" 1
check "prs: trust rate"                  "$(q 'd["pull_requests"]["trust_rate"]')" 0.5
check "prs: reasons, one per PR"         "$(q 'sorted(d["pull_requests"]["needs_human_reasons"].items())')" "[('risky:src/pay/**', 1), ('size:lines', 1)]"
check "prs: size never mattered"         "$(q 'd["pull_requests"]["reasons_always_merged_unchanged"]')" "['size:lines']"
exit $fail
