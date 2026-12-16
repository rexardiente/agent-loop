#!/usr/bin/env bash
# Test of skills/send-feedback with a fake gh (no GitHub). Run: bash tests/feedback.test.sh
set -u
fb="$(cd "$(dirname "$0")/.." && pwd)/skills/send-feedback/feedback.py"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME="$t/home" FAKE="$t" PATH="$t/bin:$PATH"; unset GIT_CONFIG_GLOBAL XDG_CONFIG_HOME
mkdir -p "$t/bin" "$HOME"
cat > "$t/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
case "$1 $2" in
  "repo view") [ -s "$FAKE/vis" ] || exit 1; cat "$FAKE/vis" ;;
  "issue list") [ -f "$FAKE/nolist" ] && exit 1; echo '[{"number":7,"title":"gate: known problem"}]' ;;
  "issue create"|"issue comment") [ -f "$FAKE/nowrite" ] && exit 1
    while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$FAKE/body"; shift; done; echo https://example/1 ;;
  *) echo "gh fake" ;;
esac
GH
chmod +x "$t/bin/gh"
fail=0 n=0
check() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1 (want '$3', got '$2')"; fail=1; }; }
send() { : > "$t/calls"; CLAUDE_CODE_SESSION_ID="$1" python3 "$fb" --body-file "$t/in" "${@:2}" > "$t/out" 2>&1; echo $?; }
writes() { grep -cE '^issue (create|comment)' "$t/calls"; }
cat > "$t/in" <<'B'
What happened: it broke in /Users/someone/work
ghp_abcdefghijklmnop1234 API_KEY="two words" postgres://u:pw@host/db me@corp.example
B

check "no inbox: exits 0"            "$(send a --title x)" 0
check "no inbox: nothing sent"       "$(writes)" 0
check "no inbox: offers the command" "$(grep -c '^! gh issue create -R rexardiente/agent-loop ' "$t/out")" 1

git config --global agent-loop.feedbackRepo me/inbox
echo PUBLIC > "$t/vis";  send b --title x >/dev/null; check "inbox is public: nothing sent" "$(writes)" 0
: > "$t/vis";            send c --title x >/dev/null; check "inbox unreachable: nothing sent" "$(writes)" 0
check "inbox unreachable: public repo not offered" "$(grep -c 'rexardiente/agent-loop' "$t/out")" 0
echo PRIVATE > "$t/vis"
touch "$t/nolist";       send d --title x >/dev/null; check "can't check duplicates: nothing sent" "$(writes)" 0; rm "$t/nolist"
touch "$t/nowrite";      send e --title x >/dev/null; check "send fails: says not sent" "$(grep -c 'NOT sent' "$t/out")" 1; rm "$t/nowrite"

check "private inbox: exits 0"       "$(send f --title 'new problem')" 0
check "private inbox: filed there"   "$(grep -c '^issue create -R me/inbox ' "$t/calls")" 1
check "private inbox: one write"     "$(writes)" 1
check "secrets and paths removed"    "$(grep -cE 'ghp_|two words|u:pw|corp.example|someone' "$t/body")" 0
check "environment added"            "$(grep -c '^- agent-loop [0-9]' "$t/body")" 1
check "same session again: refused"  "$(send f --title other)" 1
check "same session again: not sent" "$(writes)" 0
send g --title 'Gate: known problem' >/dev/null
check "same title: comments instead" "$(grep -c '^issue comment 7 -R me/inbox ' "$t/calls")/$(writes)" 1/1
send h --title y --comment 7 >/dev/null; check "--comment: adds to it" "$(grep -c '^issue comment 7 ' "$t/calls")" 1
check "--comment on unknown issue: refused" "$(send i --title y --comment 99)/$(writes)" 1/0
# a draft saved before the inbox was set up can be sent later from the same session
git config --global --unset agent-loop.feedbackRepo; rm -f "$HOME"/.agent-loop/feedback/*.md
send z --title later >/dev/null; d=$(ls "$HOME"/.agent-loop/feedback/*.md)
git config --global agent-loop.feedbackRepo me/inbox; mv "$t/in" "$t/in.bak"; cp "$d" "$t/copy"
check "draft: wrong --comment keeps it" "$(: > "$t/calls"; CLAUDE_CODE_SESSION_ID=z python3 "$fb" --title later --body-file "$d" --comment 99 >/dev/null 2>&1; echo $?; ls "$d" | wc -l | tr -d ' ')" "1
1"
CLAUDE_CODE_SESSION_ID=z python3 "$fb" --title later --body-file "$d" > "$t/out" 2>&1
check "draft: sent later"               "$(writes)" 1
check "draft: text unchanged"           "$(cmp -s "$t/copy" "$t/body" && echo same)" same
check "draft: removed once sent"        "$([ -e "$d" ] && echo kept || echo gone)" gone
mv "$t/in.bak" "$t/in"
check "draft: then the limit applies"   "$(send z --title more)" 1
exit $fail
