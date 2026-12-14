#!/usr/bin/env bash
# Self-test for skills/onboard-repo: discover.py facts and prove.sh proofs (local repos only).
# Run: bash tests/onboard.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
discover="$here/skills/onboard-repo/discover.py" prove="$here/skills/onboard-repo/prove.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
git init -q --bare "$t/origin.git"; git clone -q "$t/origin.git" "$t/r" 2>/dev/null; cd "$t/r"; git checkout -q -b main
mkdir -p src/payments db/migrations .github/workflows
echo '{"scripts":{"lint":"eslint . --fix","test":"jest","typecheck":"tsc --noEmit"},"devDependencies":{"jest":"29","typescript":"5"}}' > package.json
echo '{}' > package-lock.json
echo 'pay' > src/payments/charge.js; echo a > src/a.js; echo 'x' > db/migrations/001.sql; echo 'x' > src/a.test.js
printf 'on:\n  push:\n    branches: [main]\njobs:\n  d:\n    steps:\n      - run: npm test\n      - run: docker push ghcr.io/x/y\n' > .github/workflows/ci.yml
echo SECRET=1 > .env; echo .env > .gitignore
git add -A; git commit -qm init; git push -q origin main; git remote set-head origin main
echo "hotfix: charge rounding" >> src/payments/charge.js; git commit -qam "hotfix: charge rounding"

# discover
f=$(python3 "$discover" .)
q() { printf '%s' "$f" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
check "discover: npm"                    "$(q 'd["node"]["manager"]')" npm
check "discover: mutating lint script"   "$(q 'd["node"]["mutating_scripts"]')" "['lint']"
check "discover: jest"                   "$(q 'd["node"]["test_runners"]')" "['jest']"
check "discover: payments is sensitive"  "$(q '"src/payments" in d["sensitive_dirs"]')" True
check "discover: migrations sensitive"   "$(q '"db/migrations" in d["sensitive_dirs"]')" True
check "discover: env by name only"       "$(q 'd["env_files"]')" "['.env']"
check "discover: CI deploys on push"     "$(q '(d["ci"][0]["deploys"], d["ci"][0]["on_push_to_default"])')" "(True, True)"
check "discover: hotfix file"            "$(q 'list(d["hotfix_files"])')" "['src/payments/charge.js']"
check "discover: default branch"         "$(q 'd["default_branch"]')" main
check "discover: test files"             "$(q 'd["test_files"]')" 1
check "discover: no secret values"       "$(printf '%s' "$f" | grep -c SECRET)" 0

# other stacks
mk() { git init -q "$t/$1"; (cd "$t/$1" && eval "$2" && git add -A && git commit -qm x); }
mk y 'echo "{\"packageManager\":\"yarn@4\",\"workspaces\":[\"a\"],\"devDependencies\":{\"vitest\":\"1\"}}" > package.json; touch yarn.lock'
check "discover: yarn workspaces"        "$(python3 "$discover" "$t/y" | python3 -c 'import json,sys; n=json.load(sys.stdin)["node"]; print(n["manager"], n["monorepo"], n["test_runners"])')" "yarn ['workspaces'] ['vitest']"
mk py 'printf "[project]\nname=\"x\"\n" > pyproject.toml; mkdir tests; echo x > tests/test_a.py'
check "discover: python"                 "$(python3 "$discover" "$t/py" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["python"], d["node"], d["test_files"])')" "True None 1"
cd "$t/r"
# prove: the setup under test is uncommitted, as during onboarding
mkdir -p .claude "$t/p/typo/src" "$t/p/docs/docs"
echo 'BROKEN' > "$t/p/typo/src/bad.js"; echo 'notes' > "$t/p/docs/docs/x.md"
printf '#!/bin/sh\n[ -f .env ] || { echo "no .env"; exit 1; }\n! grep -rq BROKEN src\n' > .claude/verify.sh
printf '#!/bin/sh\ncp "$AGENT_LOOP_MAIN_CHECKOUT/.env" .env\n' > .claude/worktree-setup.sh
printf 'src/payments/**\ndb/migrations/**\n' > .claude/risky-paths
status0=$(git status --porcelain)
out=$(bash "$prove" --probe typo="$t/p/typo" . 2>&1); rc=$?
check "prove: all proven -> 0"           "$rc" 0
check "prove: setup copied .env"         "$(echo "$out" | grep -c 'PASS worktree setup')" 1
check "prove: planted error caught"      "$(echo "$out" | grep -c 'PASS probe typo caught')" 1
check "prove: tree unchanged"            "$(echo "$out" | grep -c 'PASS checks leave the tree unchanged')" 1
check "prove: main checkout untouched"   "$(git status --porcelain)" "$status0"
check "prove: worktree removed"          "$(git worktree list | wc -l | tr -d ' ')" 1
out=$(bash "$prove" --probe docs="$t/p/docs" . 2>&1); rc=$?
check "prove: missed probe -> 1"         "$rc" 1
check "prove: says NOT caught"           "$(echo "$out" | grep -c 'probe docs was NOT caught')" 1
# checks that only look at uncommitted changes miss committed work
printf '#!/bin/sh\n! git diff HEAD -- src | grep -q BROKEN\n' > .claude/verify.sh
check "prove: uncommitted-only checks miss it" "$(bash "$prove" --probe typo="$t/p/typo" . >/dev/null 2>&1; echo $?)" 1
printf '#!/bin/sh\necho x >> src/a.js\n' > .claude/verify.sh
out=$(bash "$prove" . 2>&1); rc=$?
check "prove: mutating checks -> 1"      "$rc" 1
check "prove: names the change"          "$(echo "$out" | grep -c 'checks changed files')" 1
printf '#!/bin/sh\necho boom; exit 1\n' > .claude/verify.sh
out=$(bash "$prove" . 2>&1); rc=$?
check "prove: red on main -> 3"          "$rc" 3
check "prove: shows the failure"         "$(echo "$out" | grep -c boom)" 1
printf 'src/payment/**\n' >> .claude/risky-paths
out=$(bash "$prove" --globs-only . 2>&1); rc=$?
check "globs: typo -> 1"                 "$rc" 1
check "globs: names it"                  "$(echo "$out" | grep -c 'src/payment/\*\* matches no files')" 1
check "globs: real ones pass"            "$(echo "$out" | grep -c '^PASS risky path')" 2
check "main checkout still untouched"    "$(git status --porcelain | grep -vc '^?? .claude/')" 0
exit $fail
