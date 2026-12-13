#!/usr/bin/env bash
# SessionStart hook: record each opted-in repo's state, so the Stop gate only holds the agent
# to changes made during this session, not to work already sitting in a repo.
set -u
input=$(cat)
field() { printf '%s' "$input" | sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p"; }
sid=$(field session_id); [ -n "$sid" ] || exit 0
base=${CLAUDE_PROJECT_DIR:-$(field cwd)}; base=${base:-$(pwd)}
. "$(dirname "$0")/repos.sh"
while IFS= read -r root; do
  [ -x "$root/.claude/verify.sh" ] || continue
  state=$(state_dir "$root")
  # Once per session: SessionStart also fires on resume and after compaction, and a later
  # write would bless whatever the agent had broken by then.
  [ -e "$state/baseline-$sid" ] || fingerprint "$root" > "$state/baseline-$sid"
  # keep the folder small: drop session files older than 14 days
  find "$state" \( -name 'baseline-*' -o -name 'touched-*' -o -name 'fails-*' \) -mtime +14 -delete 2>/dev/null
done < <(list_repos "$base")
registry="${AGENT_LOOP_STATE:-${TMPDIR:-/tmp}/agent-loop-sessions}"
[ -d "$registry" ] && find "$registry" -type f -mtime +14 -delete 2>/dev/null
exit 0
