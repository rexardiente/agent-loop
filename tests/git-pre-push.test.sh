#!/usr/bin/env bash
# Self-test for hooks/git-pre-push.py + scripts/install-git-hook.sh, with real pushes to a local remote.
# Run: bash tests/git-pre-push.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
install="$here/scripts/install-git-hook.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
git init -q --bare "$t/origin.git"
git clone -q "$t/origin.git" "$t/w" 2>/dev/null; cd "$t/w"
git checkout -q -b main; mkdir .claude; echo development > .claude/ship-base
git add -A; git commit -qm init; git push -q origin main main:development; git remote set-head origin main
fail=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
tip() { git ls-remote "$t/origin.git" "refs/heads/$1" | cut -c1-40; }
agent() { CLAUDECODE=1 "$@" >/dev/null 2>&1; echo $?; }
human() { env -u CLAUDECODE "$@" >/dev/null 2>&1; echo $?; }

# a hook that was already there must keep running
printf '#!/bin/sh\necho ran >> "%s/prior"\n' "$t" > .git/hooks/pre-push; chmod +x .git/hooks/pre-push
bash "$install" >/dev/null
check "keeps prior hook as pre-push.local" "$([ -x .git/hooks/pre-push.local ] && echo yes)" yes
bash "$install" >/dev/null
check "reinstall is idempotent"            "$(grep -c 'echo ran' .git/hooks/pre-push.local)" 1

git checkout -q -b feat; echo a > a.txt; git add a.txt; git commit -qm a
before=$(tip main)
check "agent: push main refused"           "$(agent git push origin feat:main)" 1
check "agent: main unchanged"              "$(tip main)" "$before"
check "agent: push ship-base refused"      "$(agent git push origin feat:development)" 1
check "agent: delete main refused"         "$(agent git push origin :main)" 1
printf '#!/bin/sh\ngit push origin feat:main\n' > "$t/sneaky.sh"
check "agent: push from a script refused"  "$(agent sh "$t/sneaky.sh")" 1
check "agent: feature branch allowed"      "$(agent git push -u origin feat)" 0
check "prior hook ran"                     "$([ -s "$t/prior" ] && echo yes)" yes
check "human: push main allowed"           "$(human git push origin feat:main)" 0
check "human: main moved"                  "$(tip main)" "$(git rev-parse feat)"

# a failing prior hook still blocks, for agents and humans alike
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-push.local
echo b >> a.txt; git commit -qam b
check "prior hook failure still blocks"    "$(human git push origin feat)" 1

bash "$install" --uninstall >/dev/null
check "uninstall restores prior hook"      "$(grep -c 'exit 1' .git/hooks/pre-push)" 1
check "uninstall removes guard copy"       "$([ -e .git/hooks/agent-loop-push-guard.py ] && echo yes || echo no)" no
# a hooks dir inside the repo (husky) is refused, leaving the tree clean
git config core.hooksPath .husky; mkdir -p .husky
out=$(bash "$install" 2>&1); check "in-repo hooks dir refused" "$?" 1
check "in-repo refusal says why"   "$(printf '%s' "$out" | grep -c 'inside the repo')" 1
check "in-repo: nothing written"   "$(ls -A .husky | wc -l | tr -d ' ')" 0
# run straight from the plugin (the husky route) still blocks agents
printf '#!/bin/sh\nexec python3 "%s/hooks/git-pre-push.py" "$@"\n' "$here" > .husky/pre-push; chmod +x .husky/pre-push
check "plugin-path hook blocks agent" "$(agent git push origin feat:main)" 1
git config --unset core.hooksPath
# --workspace: installs in opted-in repos only, cloned or symlinked
ws=$(mktemp -d); ext=$(mktemp -d); trap 'rm -rf "$t" "$ws" "$ext"' EXIT
for r in "$ws/opted" "$ws/plain" "$ext/linked"; do git init -q "$r"; done
for r in "$ws/opted" "$ext/linked"; do mkdir "$r/.claude"; printf '#!/bin/sh\n' > "$r/.claude/verify.sh"; chmod +x "$r/.claude/verify.sh"; done
ln -s "$ext/linked" "$ws/linked"; mkdir "$ws/notes"
out=$(bash "$install" --workspace "$ws" 2>&1); check "workspace install exits 0" "$?" 0
check "workspace: opted repo hooked"    "$(grep -c 'agent-loop pre-push' "$ws/opted/.git/hooks/pre-push")" 1
check "workspace: symlinked repo hooked" "$(grep -c 'agent-loop pre-push' "$ext/linked/.git/hooks/pre-push")" 1
check "workspace: plain repo untouched" "$([ -e "$ws/plain/.git/hooks/pre-push" ] && echo yes || echo no)" no
check "workspace: says it skipped"      "$(printf '%s' "$out" | grep -c 'skip plain')" 1
# --workspace where the root is itself a repo holding linked repos (the niksen layout)
rw=$(mktemp -d); trap 'rm -rf "$t" "$ws" "$ext" "$rw"' EXIT
git init -q "$rw"; mkdir "$rw/.claude"; printf '#!/bin/sh\n' > "$rw/.claude/verify.sh"
git init -q "$ext/linked2"; mkdir "$ext/linked2/.claude"; printf '#!/bin/sh\n' > "$ext/linked2/.claude/verify.sh"; ln -s "$ext/linked2" "$rw/linked2"
bash "$install" --workspace "$rw" >/dev/null 2>&1
check "repo-root workspace: root hooked"   "$(grep -c 'agent-loop pre-push' "$rw/.git/hooks/pre-push" 2>/dev/null)" 1
check "repo-root workspace: linked hooked" "$(grep -c 'agent-loop pre-push' "$ext/linked2/.git/hooks/pre-push" 2>/dev/null)" 1
exit $fail
