#!/usr/bin/env bash
# Self-test for skills/ship-pr/ship-pr.sh decisions (dry run, local remote, no GitHub).
# Run: bash tests/ship-pr.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
ship="$here/skills/ship-pr/ship-pr.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
git init -q --bare "$t/origin.git"
git clone -q "$t/origin.git" "$t/w" 2>/dev/null; cd "$t/w"
git checkout -q -b main
mkdir .claude src; printf '#!/bin/sh\n[ ! -f src/broken ]\n' > .claude/verify.sh; chmod +x .claude/verify.sh
echo a > src/a.js; git add -A; git commit -qm init; git push -q origin main
fail=0
BASE=main  # empty = let ship-pr resolve it (ship-base, then origin/HEAD)
decide() { bash "$ship" ${BASE:+--base "$BASE"} --dry-run 2>/dev/null | sed -n 's/.*Decision: \*\*\(.*\)\*\*/\1/p'; }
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
case_ "clock.js is not a lockfile" routine     "echo x > src/clock.js"
case_ "yarn.lock"                  needs-human "echo x > yarn.lock"
case_ ".env file"                  needs-human "echo X=1 > .env"
case_ "auth code"                  needs-human "mkdir -p src/auth; echo x > src/auth/login.js"
case_ "nested go.mod"              needs-human "mkdir -p svc; echo x > svc/go.mod"
# Per-repo size limits (.claude/size-limits); the env still wins.
git checkout -q main; printf 'files=30\nlines=1000\n' > .claude/size-limits; git add -A; git commit -qm limits; git push -q origin main
case_ "500 lines under a 1000 limit"  routine     "seq 1 500 > src/big.js"
check "env overrides the file" "$(AGENT_LOOP_MAX_LINES=400 decide)" needs-human
git checkout -q main; git rm -q .claude/size-limits; git commit -qm nolimits; git push -q origin main
# git-flow: agents merge into development; main is the default branch and protected.
git remote set-head origin main
git checkout -q main; git push -q origin main:development
case_ "develop exists, no ship-base" needs-human "echo d >> src/a.js"
check "asks for ship-base" "$(bash "$ship" --base main --dry-run 2>/dev/null | grep -c 'no .claude/ship-base')" 1
git checkout -q main; echo development > .claude/ship-base; git add -A; git commit -qm sb
git push -q origin main; git push -q origin main:development
BASE=
case_ "resolves to ship-base"      routine     "echo e >> src/a.js"
check "summary shows base" "$(bash "$ship" --dry-run 2>/dev/null | grep -c 'Base: feat → development')" 1
BASE=main
case_ "base is protected default"  needs-human "echo f >> src/a.js"
git checkout -q main; printf 'main\nrelease/*\n' > .claude/protected-branches; git add -A; git commit -qm pb
git push -q origin main; git push -q origin main:development main:release/1
BASE=release/1
case_ "protected glob"             needs-human "echo g >> src/a.js"
check "protected glob reason" "$(bash "$ship" --base release/1 --dry-run 2>/dev/null | grep -c 'release/1 is a protected branch')" 1
BASE=development
case_ "ship-base, listed protects" routine     "echo h >> src/a.js"
git checkout -q main
out=$(bash "$ship" --dry-run 2>&1); check "refuses protected branch" "$?" 1
check "refusal says protected" "$(printf '%s' "$out" | grep -c 'on protected branch main')" 1
git checkout -q main; git rm -q .claude/ship-base .claude/protected-branches; git commit -qm nosb
git push -q origin main; git push -q origin --delete development release/1
BASE=main
git checkout -q main; printf 'docs/**\n' > .claude/risky-paths; git add -A; git commit -qm rp; git push -q origin main
case_ "custom risky path"          needs-human "mkdir -p docs; echo x > docs/x.md"
case_ "custom list drops defaults" routine     "mkdir -p db/migrations; echo x > db/migrations/002.sql"
git checkout -q main; git rm -q .claude/verify.sh; git commit -qm nov; git push -q origin main
case_ "no verify.sh"               needs-human "echo c >> src/a.js"
git checkout -q main
out=$(bash "$ship" --base main --dry-run 2>&1); check "refuses default branch" "$?" 1
git checkout -q feat; echo dirty >> src/a.js
out=$(bash "$ship" --base main --dry-run 2>&1); check "refuses dirty tree" "$?" 1
nr=$(mktemp -d); out=$(cd "$nr" && bash "$ship" --dry-run 2>&1); rc=$?; rm -rf "$nr"
check "outside a repo: refused"        "$rc" 1
check "outside a repo: says cd first"  "$(printf '%s' "$out" | grep -c 'cd into the repo you changed first')" 1
# a workspace root that is a repo with no commits gets the same hint as a plain folder
er=$(mktemp -d); git init -q "$er"; out=$(cd "$er" && bash "$ship" --dry-run 2>&1); rc=$?; rm -rf "$er"
check "root repo with no commits: refused"  "$rc" 1
check "root repo with no commits: cd hint"  "$(printf '%s' "$out" | grep -c 'cd into the repo you changed first')" 1
exit $fail
