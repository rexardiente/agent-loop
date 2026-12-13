#!/usr/bin/env bash
# Self-test for skills/ship-pr/ship-pr.sh decisions (dry run, local remote, no GitHub).
# Run: bash tests/ship-pr.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
ship="$here/skills/ship-pr/ship-pr.sh"
guard="$here/hooks/merge-guard.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
git init -q --bare "$t/origin.git"
git clone -q "$t/origin.git" "$t/w" 2>/dev/null; cd "$t/w"
git checkout -q -b main
mkdir .claude src; printf '#!/bin/sh\n[ ! -f src/broken ]\n' > .claude/verify.sh; chmod +x .claude/verify.sh
echo a > src/a.js; git add -A; git commit -qm init; git push -q origin main
fail=0
decide() { bash "$ship" --base main --dry-run 2>/dev/null | sed -n 's/.*Decision: \*\*\(.*\)\*\*/\1/p'; }
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
case_() { # name, expected, setup commands...
  local name=$1 want=$2; shift 2
  git checkout -q main; git branch -qD feat 2>/dev/null; git checkout -q -b feat
  eval "$*"; git add -A; git commit -qm "$name" >/dev/null
  check "$name" "$(decide)" "$want"
}
case_ "small source change"        routine     "echo b >> src/a.js"
case_ "migration"                  needs-human "mkdir -p db/migrations; echo x > db/migrations/001.sql"
case_ "root package.json"          needs-human "echo {} > package.json"
case_ "agent rules (.claude)"      needs-human "echo x >> .claude/verify.sh"
case_ "workflow (.github)"         needs-human "mkdir -p .github; echo x > .github/ci.yml"
case_ "too many lines"             needs-human "seq 1 500 > src/big.js"
case_ "too many files"             needs-human "for i in \$(seq 1 31); do echo \$i > src/f\$i.js; done"
case_ "failing checks"             needs-human "touch src/broken"
git checkout -q main; printf 'docs/**\n' > .claude/risky-paths; git add -A; git commit -qm rp; git push -q origin main
case_ "custom risky path"          needs-human "mkdir -p docs; echo x > docs/x.md"
case_ "custom list drops defaults" routine     "mkdir -p db/migrations; echo x > db/migrations/002.sql"
git checkout -q main; git rm -q .claude/verify.sh; git commit -qm nov; git push -q origin main
case_ "no verify.sh"               needs-human "echo c >> src/a.js"
git checkout -q main
out=$(bash "$ship" --base main --dry-run 2>&1); check "refuses default branch" "$?" 1
git checkout -q feat; echo dirty >> src/a.js
out=$(bash "$ship" --base main --dry-run 2>&1); check "refuses dirty tree" "$?" 1
g() { printf '{"tool_input":{"command":"%s"}}' "$1" | bash "$guard" 2>/dev/null; echo $?; }
check "guard blocks gh pr merge"    "$(g 'gh pr merge 12 --squash')" 2
check "guard blocks api merge"      "$(g 'gh api -X PUT repos/o/r/pulls/12/merge')" 2
check "guard allows ship-pr"        "$(g 'bash ship-pr.sh --title x')" 0
exit $fail
