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
printf '#!/bin/sh\nexit 0\n' > .claude/verify.sh; chmod +x .claude/verify.sh  # opted in
git add -A; git commit -qm init; git push -q origin main; git remote set-head origin main
git remote set-url origin git@github.com:o/r.git; git remote set-url --push origin "$t/origin.git"  # GitHub-style name: o/r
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
# wrappers in front of git
block 'env git push origin main'
block 'env -i PATH=/usr/bin git push origin main'
block 'command git push origin main'
block 'nohup git push origin main'
block 'time git push origin main'
block 'exec git push origin main'
block 'sudo -u someone git push origin main'
block 'timeout 60 git push origin main'
block 'nice -n 5 git push origin main'
block 'xargs -n1 git push origin main'
block 'env bash -c "git push origin main"'
allow 'timeout 60 git push -u origin feat'
allow 'env FOO=1 git push origin feat'
allow 'time yarn test'
# ways to switch off the git pre-push hook
block 'git push --no-verify origin feat'
block 'git -c core.hooksPath=/dev/null push origin feat'
block 'git -c core.hookspath=/tmp/x push origin feat'
block 'CLAUDECODE= git push origin feat'
block 'CLAUDECODE=0 ./scripts/release.sh'
block 'env -u CLAUDECODE git push origin feat'
block 'unset CLAUDECODE; ./push.sh'
allow 'git commit --no-verify -m x'
allow 'echo $CLAUDECODE'
block 'FOO=1 CLAUDECODE=0 git push origin feat'
block 'export CLAUDECODE=0'
allow 'env | grep CLAUDECODE=1'
# switching the hook off for good
block 'git config core.hooksPath /tmp/none'
block 'git config --local core.hookspath .husky'
block 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/x git push origin feat'
block 'rm .git/hooks/pre-push'
block 'chmod -x .git/hooks/pre-push'
block 'echo "" > .git/hooks/pre-push'
block 'bash scripts/install-git-hook.sh --uninstall'
allow 'bash scripts/install-git-hook.sh'
# gh api writes that move a protected branch without a push
block 'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc'
block 'gh api --method=PATCH /repos/o/r/git/refs/heads/development -f sha=abc'
block 'gh api -X DELETE repos/o/r/git/refs/heads/main'
block 'gh api repos/o/r/merges -f base=main -f head=feat'
block 'gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA=='
block "gh api graphql -f query='mutation { mergePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }'"
block 'env gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc'
allow 'gh api -X PATCH repos/o/r/git/refs/heads/feat -f sha=abc'
block 'gh api -XDELETE repos/o/r/git/refs/heads/main'
allow 'gh api -XGET repos/o/r/git/refs/heads/main'
# targets only known at run time
block 'B=main; git push origin $B'
block 'git push origin "$(echo main)"'
block 'git push origin HEAD:`echo main`'
block 'echo main | xargs git push origin'
allow 'gh api repos/o/r/git/refs/heads/main'
allow 'gh api repos/o/r/contents/README.md'
allow 'gh api repos/o/r/pulls --jq ".[].number"'
allow "gh api graphql -f query='query { viewer { login } }'"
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
# direct merges (was merge-guard.sh)
block 'gh pr merge 12 --squash'
block 'gh api -X PUT repos/o/r/pulls/12/merge'
block 'bash -c "gh pr merge 12"'
allow 'gh api repos/o/r/pulls/12/merge'
allow 'bash ship-pr.sh --title x'

# opt-in per repo, and workspaces of repos (cloned or symlinked)
ws=$(mktemp -d); ext=$(mktemp -d); trap 'rm -rf "$t" "$ws" "$ext"' EXIT
git init -q "$ws/plain"; git -C "$ws/plain" commit -q --allow-empty -m init
git init -q "$ext/linked"; git -C "$ext/linked" remote add origin https://github.com/acme/linked.git; ln -s "$ext/linked" "$ws/linked"  # its own origin: not opted in until it gets verify.sh
ln -s "$t/w" "$ws/opted"
allow 'git push origin main'                      "$ws/plain"
allow 'gh pr merge 3'                             "$ws/plain"
allow 'git config core.hooksPath .husky'          "$ws/plain"
block 'cd opted && git push origin main'          "$ws"
block 'git -C opted push origin main'             "$ws"
block 'cd opted && gh pr merge 3'                 "$ws"
allow 'cd plain && git push origin main'          "$ws"
allow 'cd plain && gh pr merge 3'                 "$ws"
block 'rm opted/.git/hooks/pre-push'              "$ws"
allow 'cd linked && git push origin main'         "$ws"   # symlinked, not opted in
mkdir -p "$ext/linked/.claude"; printf '#!/bin/sh\nexit 0\n' > "$ext/linked/.claude/verify.sh"; chmod +x "$ext/linked/.claude/verify.sh"
block 'cd linked && git push origin main'         "$ws"   # symlinked, now opted in
# gh commands are judged by the repo they name, from anywhere (o/r is the opted-in repo)
git init -q "$ext/other"; git -C "$ext/other" remote add origin https://github.com/acme/other.git; ln -s "$ext/other" "$ws/other"
export CLAUDE_PROJECT_DIR="$ws"   # a session opened at the workspace root, then cd'd around
for at in "$ws" "$ws/plain"; do
  block 'gh pr merge 16 -R o/r'                                       "$at"
  block 'gh pr -R o/r merge 16'                                       "$at"
  block 'gh pr merge https://github.com/o/r/pull/16'                  "$at"
  block 'GH_REPO=o/r gh pr merge 16'                                  "$at"
  block 'gh api -X PUT repos/o/r/pulls/16/merge'                      "$at"
  block 'gh api -X PATCH repos/O/R/git/refs/heads/main -f sha=abc'    "$at"
  block 'gh pr merge 16 -R github.com/o/r'                            "$at"
  allow 'gh pr merge 16 -R acme/other'                                "$at"
  allow 'gh api -X PATCH repos/acme/other/git/refs/heads/main -f sha=x' "$at"
done
for at in "$ws" "$ws/plain"; do
  block "gh api graphql -f query='mutation { mergePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }'" "$at"
  block 'export GH_REPO=o/r; gh pr merge 16'                          "$at"
  block 'env GH_REPO=o/r gh pr merge 16'                              "$at"
  allow "gh api graphql -f query='query { viewer { login } }'"        "$at"
  allow 'export GH_REPO=acme/other; gh pr merge 16'                   "$at"
done
block 'gh pr merge 16 -R $REPO'                                       "$ws/plain"
allow 'gh pr merge 16'                                                "$ws/plain"   # names nothing: plain's own rules
unset CLAUDE_PROJECT_DIR
# the session root, not the folder a command runs in, decides hook-tamper checks
tamper() { check "blocks from plain (session at ws): $1" "$(CLAUDE_PROJECT_DIR="$ws" g "$1" "$ws/plain")" 2; }
tamper 'rm ../opted/.git/hooks/pre-push'
tamper 'git -C ../opted config core.hooksPath /x'
# switching opt-in off doesn't switch the rules off
chmod -x "$t/w/.claude/verify.sh"
block 'gh pr merge 16'
block 'git push origin main'
mv "$t/w/.claude/verify.sh" "$t/w/.claude/verify.sh.off"
block 'gh pr merge 16'                                                # still on origin's default branch
block 'cd opted && git push origin main'                              "$ws"
mv "$t/w/.claude/verify.sh.off" "$t/w/.claude/verify.sh"; chmod +x "$t/w/.claude/verify.sh"
# git-flow: verify.sh is only on origin/development (not yet on main), then deleted locally
gf=$(mktemp -d); git init -q --bare "$gf/o.git"; git clone -q "$gf/o.git" "$gf/w" 2>/dev/null
git -C "$gf/w" checkout -q -b main; git -C "$gf/w" commit -q --allow-empty -m init; git -C "$gf/w" push -q origin main
git -C "$gf/w" checkout -q -b development; mkdir "$gf/w/.claude"; printf '#!/bin/sh\n' > "$gf/w/.claude/verify.sh"
git -C "$gf/w" add -A; git -C "$gf/w" commit -qm optin; git -C "$gf/w" push -q origin development
git -C "$gf/w" checkout -q main; git -C "$gf/w" remote set-head origin main; git -C "$gf/w" fetch -q
block 'git push origin main'                                          "$gf/w"   # verify.sh only on origin/development
rm -rf "$gf"
cd "$t/w"
# Merge switch: only a person turns it on, by starting the session with it set.
# Fake gh for the merge switch's base lookup: prints $FAKE_BASE, fails when it is empty.
mkdir "$t/bin"; printf '#!/bin/sh\n[ -n "$FAKE_BASE" ] && echo "$FAKE_BASE"\n' > "$t/bin/gh"; chmod +x "$t/bin/gh"
export PATH="$t/bin:$PATH" FAKE_BASE=development
gm() { # command [env value] -> guard exit, cwd = the opted-in repo
  CMD=$1 python3 -c 'import json,os; print(json.dumps({"tool_input":{"command":os.environ["CMD"]},"cwd":os.getcwd()}))' \
    | AGENT_LOOP_ALLOW_MERGE=${2:-} python3 "$guard" 2>/dev/null; echo $?
}
ge() { # tool_input json -> guard exit
  printf '%s' "$1" | python3 -c 'import json,sys; print(json.dumps({"tool_name":"Edit","tool_input":json.load(sys.stdin),"cwd":"/"}))' \
    | python3 "$guard" 2>/dev/null; echo $?
}
check "switch off: gh pr merge blocked"            "$(gm 'gh pr merge 12 --squash')" 2
check "switch on: gh pr merge allowed"             "$(gm 'gh pr merge 12 --squash' 1)" 0
check "switch = 0: still blocked"                  "$(gm 'gh pr merge 12' 0)" 2
check "switch on: PR into main (protected, not ship-base) blocked"  "$(FAKE_BASE=main gm 'gh pr merge 12' 1)" 2
check "switch on: PR into an unprotected branch allowed"            "$(FAKE_BASE=feat/x gm 'gh pr merge 12' 1)" 0
check "switch on: base lookup fails, blocked"                       "$(FAKE_BASE= gm 'gh pr merge 12' 1)" 2
check "switch on: nested in bash -c, PR into main blocked"          "$(FAKE_BASE=main gm "bash -c 'gh pr merge 12'" 1)" 2
mv .claude/ship-base "$t/sb"
check "no ship-base, trunk repo: PR into default branch allowed"    "$(FAKE_BASE=main gm 'gh pr merge 12' 1)" 0
git update-ref refs/remotes/origin/development HEAD
check "no ship-base, git-flow repo: PR into main blocked"           "$(FAKE_BASE=main gm 'gh pr merge 12' 1)" 2
check "no ship-base, git-flow repo: PR into development allowed"    "$(FAKE_BASE=development gm 'gh pr merge 12' 1)" 0
git update-ref -d refs/remotes/origin/development
echo main > .claude/ship-base
check "ship-base main (trunk): PR into main allowed"                "$(FAKE_BASE=main gm 'gh pr merge 12' 1)" 0
mv "$t/sb" .claude/ship-base
check "switch on: push to main still blocked"      "$(gm 'git push origin main' 1)" 2
check "switch on: gh api merge still blocked"      "$(gm 'gh api -X PUT repos/o/r/pulls/12/merge' 1)" 2
check "agent sets it inline: blocked"              "$(gm 'AGENT_LOOP_ALLOW_MERGE=1 gh pr merge 12')" 2
check "agent exports it: blocked"                  "$(gm 'export AGENT_LOOP_ALLOW_MERGE=1')" 2
check "agent writes it via echo: blocked"          "$(gm 'echo AGENT_LOOP_ALLOW_MERGE >> .claude/settings.local.json')" 2
check "agent edits it into settings: blocked"      "$(ge '{"file_path":"/x/.claude/settings.local.json","old_string":"{","new_string":"{\"env\":{\"AGENT_LOOP_ALLOW_MERGE\":\"1\"},"}')" 2
check "ordinary edit: allowed"                     "$(ge '{"file_path":"/x/a.ts","old_string":"a","new_string":"b"}')" 0
msg=$(CMD='gh pr merge 12' python3 -c 'import json,os; print(json.dumps({"tool_input":{"command":os.environ["CMD"]},"cwd":os.getcwd()}))' | python3 "$guard" 2>&1 >/dev/null)
check "block message tells the person how"         "$(echo "$msg" | grep -c 'AGENT_LOOP_ALLOW_MERGE=1')" 1
exit $fail
