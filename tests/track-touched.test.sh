#!/usr/bin/env bash
# Self-test for hooks/track-touched.py: which tool calls mark a repo as touched by a session.
# Run: bash tests/track-touched.test.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
track="$here/hooks/track-touched.py"
ws=$(mktemp -d); ext=$(mktemp -d); trap 'rm -rf "$ws" "$ext"' EXIT
for r in "$ws/opted" "$ws/plain" "$ext/linked"; do git init -q "$r"; done
for r in "$ws/opted" "$ext/linked"; do mkdir "$r/.claude"; printf '#!/bin/sh\n' > "$r/.claude/verify.sh"; chmod +x "$r/.claude/verify.sh"; done
ln -s "$ext/linked" "$ws/linked"; echo x > "$ws/opted/a.txt"
fail=0 n=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
call() { # tool input-json cwd -> fresh session id; marks land in touched-<sid>
  n=$((n+1)); sid="s$n"
  TOOL=$1 INP=$2 CWD=${3:-$ws} SID=$sid python3 -c 'import json,os; print(json.dumps({"session_id":os.environ["SID"],"tool_name":os.environ["TOOL"],"tool_input":json.loads(os.environ["INP"]),"cwd":os.environ["CWD"]}))' | python3 "$track"
}
touched() { # repo -> yes/no for the last call's session
  [ -e "$(git -C "$1" rev-parse --absolute-git-dir)/agent-loop/touched-$sid" ] && echo yes || echo no
}
bash_() { call Bash "$(python3 -c 'import json,sys; print(json.dumps({"command":sys.argv[1]}))' "$1")" "${2:-$ws}"; }

call Write "{\"file_path\":\"$ws/opted/new/deep/f.ts\"}"; check "Write new file in opted repo"      "$(touched "$ws/opted")" yes
call Edit  "{\"file_path\":\"opted/a.txt\"}";               check "Edit, relative path"              "$(touched "$ws/opted")" yes
call Write "{\"file_path\":\"$ws/plain/f\"}";               check "Write in non-opted repo: no mark" "$([ -d "$ws/plain/.git/agent-loop" ] && echo yes || echo no)" no
call Write "{\"file_path\":\"$ws/linked/f\"}";              check "Write via symlinked repo"         "$(touched "$ext/linked")" yes
bash_ 'cd opted && npm test';                                check "Bash: cd into repo"               "$(touched "$ws/opted")" yes
bash_ "sed -i '' s/x/y/ opted/a.txt";                        check "Bash: path argument"              "$(touched "$ws/opted")" yes
bash_ 'git -C opted commit -qm x';                           check "Bash: git -C commit"              "$(touched "$ws/opted")" yes
bash_ 'npm run build' "$ws/opted";                           check "Bash: runs in the repo"           "$(touched "$ws/opted")" yes
bash_ 'bash -c "cd linked && touch y"';                      check "Bash: inside bash -c"             "$(touched "$ext/linked")" yes
bash_ 'git -C opted status';                                 check "read-only: git status"            "$(touched "$ws/opted")" no
bash_ 'ls opted && cat opted/a.txt | grep x';                check "read-only: ls, cat, grep"         "$(touched "$ws/opted")" no
bash_ 'git -C opted log --oneline';                          check "read-only: git log"               "$(touched "$ws/opted")" no
bash_ 'gh pr view 3' "$ws/opted";                            check "read-only: gh"                    "$(touched "$ws/opted")" no
bash_ 'cd plain && make';                                    check "Bash in non-opted repo: no mark"  "$([ -d "$ws/plain/.git/agent-loop" ] && echo yes || echo no)" no
call Bash '{"command":"echo \"unbalanced"}';                 check "unparseable command: no crash"    "$?" 0
export AGENT_LOOP_STATE="$ws/registry" CLAUDE_PROJECT_DIR="$ws"
bash_ "$(printf 'cd opted && cat > x.ts <<%sEOF%s\n// don%st do this\nEOF' "'" "'" "'")"; check "heredoc with an apostrophe still marks" "$(touched "$ws/opted")" yes
call Bash '{"command":12}';                                  check "forced error: fails closed (marks)" "$(touched "$ws/opted")" yes
bash_ 'find opted -name "*.tmp" -delete';                     check "find -delete marks"               "$(touched "$ws/opted")" yes
bash_ 'find opted -name "*.ts"';                              check "plain find is read-only"          "$(touched "$ws/opted")" no
call Write "{\"file_path\":\"$ws/opted/z.ts\"}";               check "registry lists the touched repo"  "$(grep -c "opted$" "$ws/registry/$sid")" 1
unset AGENT_LOOP_STATE CLAUDE_PROJECT_DIR
exit $fail
