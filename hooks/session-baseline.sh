#!/usr/bin/env bash
# SessionStart hook: record each opted-in repo's state, so the Stop gate only holds the agent
# to changes made during this session, not to work already sitting in a repo. Also keeps
# .claude/worktrees/ out of git status, and warns when another session is active in the same
# checkout.
set -u
input=$(cat)
field() { printf '%s' "$input" | sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p"; }
sid=$(field session_id); [ -n "$sid" ] || exit 0
base=${CLAUDE_PROJECT_DIR:-$(field cwd)}; base=${base:-$(pwd)}
. "$(dirname "$0")/repos.sh"
own=$(git -C "$base" rev-parse --show-toplevel 2>/dev/null || true)
warn=
while IFS= read -r root; do
  # A registered local setup (onboard-repo) that lost files, e.g. to git clean -X: say so, since
  # nothing else would notice the protection is gone.
  if [ -f "$(setup_marker "$root")" ]; then
    missing=$(while IFS= read -r f; do [ -n "$f" ] && [ ! -e "$(setup_file "$root" "$f")" ] && printf '%s ' ".claude/$f"; done < "$(setup_marker "$root")")
    [ -n "$missing" ] && warn="${warn:+$warn
}agent-loop: $(basename "$root") was set up for agent-loop on this machine, but ${missing% } is missing, so its checks no longer run. Restore it (rerun the onboard-repo skill) before working there."
  fi
  [ -e "$(setup_file "$root" verify.sh)" ] || continue
  exclude_worktrees "$root"
  state=$(state_dir "$root")
  # Another session active in this same checkout in the last 30 minutes? (its baseline or
  # touched file was written recently). Two sessions in one checkout see each other's
  # half-done changes; a worktree per session keeps them apart.
  if [ "$root" = "$own" ]; then
    # touched-* only: a workspace-root session writes baselines everywhere without working there.
    others=$(cd "$state" && for f in touched-*; do
               [ -e "$f" ] || continue
               id=${f#touched-}; [ "$id" = "$sid" ] && continue          # never itself (resume, compaction)
               [ -n "$(find "$f" -mmin -30 2>/dev/null)" ] && echo "${id:0:8}"
             done | sort -u | tr '\n' ' ')
    [ -n "$others" ] && warn="${warn:+$warn
}agent-loop: another Claude Code session (${others% }) worked in this checkout in the last 30 minutes. Two sessions in one checkout see each other's half-done changes and can block each other's checks. Start this task in its own worktree instead: cd <repo> && claude -w <task-name>"
  fi
  # Once per session: SessionStart also fires on resume and after compaction, and a later
  # write would bless whatever the agent had broken by then.
  [ -e "$state/baseline-$sid" ] || fingerprint "$root" > "$state/baseline-$sid"
  # The commit the session started on, for rebaseline.py to notice when the repo moves.
  [ -e "$state/head-$sid" ] || git -C "$root" rev-parse -q --verify HEAD > "$state/head-$sid" 2>/dev/null || true
  # keep the folder small: drop session files older than 14 days
  find "$state" \( -name 'baseline-*' -o -name 'touched-*' -o -name 'fails-*' -o -name 'head-*' \) -mtime +14 -delete 2>/dev/null
done < <(list_repos "$base")
registry="${AGENT_LOOP_STATE:-${TMPDIR:-/tmp}/agent-loop-sessions}"
mkdir -p "$registry"
[ -e "$registry/$sid.start" ] || date +%s > "$registry/$sid.start"   # session start, for rebaseline.py
[ -d "$registry" ] && find "$registry" -type f -mtime +14 -delete 2>/dev/null
if [ -n "$warn" ]; then
  python3 -c 'import json,sys; m=sys.argv[1]; print(json.dumps({"systemMessage": m, "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": m + " Tell the user this before starting work."}}))' "$warn"
fi
exit 0
