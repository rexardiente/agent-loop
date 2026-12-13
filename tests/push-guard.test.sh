#!/usr/bin/env bash
# Self-test for hooks/push-guard.py (local repos, no GitHub).
# Run: bash tests/push-guard.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
guard="$here/hooks/push-guard.py"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
git init -q --bare "$t/origin.git"
git clone -q "$t/origin.git" "$t/w" 2>/dev/null; cd "$t/w"
git checkout -q -b main
mkdir .claude; echo development > .claude/ship-base
git add -A; git commit -qm init; git push -q origin main; git remote set-head origin main
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
g() { # command [cwd] -> exit code of the guard
  CMD=$1 CWD=${2:-$t/w} python3 -c 'import json,os; print(json.dumps({"tool_input":{"command":os.environ["CMD"]},"cwd":os.environ["CWD"]}))' \
    | python3 "$guard" 2>/dev/null; echo $?
}
block() { check "blocks: $1" "$(g "$1" "${2:-}")" 2; }
allow() { check "allows: $1" "$(g "$1" "${2:-}")" 0; }

git checkout -q -b feat
block 'git push origin main'
block 'git push origin HEAD:main'
block 'git push -f origin +main'
block 'git push --force origin feat:main'
block 'git push origin refs/heads/main'
block 'git push origin :main'
block 'git push origin development'          # the declared ship-base
block 'git push origin master'               # main/master always protected
block 'git push --all origin'
block 'git status && git push origin main'
block "git -C $t/w push origin main" /
block "cd $t/w && git push origin main" /
block 'GIT_TRACE=0 git push origin main'
block 'bash -c "git push origin main"'
block "sh -c 'cd /tmp && git -C $t/w push origin main'"
block 'zsh -lc "git status; git push origin main"'
block 'eval "git push origin main"'
allow 'bash -c "git push origin feat"'
allow 'bash scripts/build.sh'
allow 'git push -u origin feat'
allow 'git push origin feat/maintenance'
allow 'git push origin main-fix'
allow 'git push'                             # current branch is feat
allow 'git push origin v1.0'
allow 'git status'
allow 'echo git push origin main'
allow 'git commit -m "push to main"'
allow 'git push origin "unbalanced'          # unparseable: left to the shell

git checkout -q main
block 'git push'                             # bare push from a protected branch
block 'git push origin'
git checkout -q feat
printf 'release/*\n' > .claude/protected-branches
block 'git push origin release/2.0'
allow 'git push origin releases-notes'
exit $fail
