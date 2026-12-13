#!/usr/bin/env bash
# Install (or remove) agent-loop's git pre-push hook in a repo.
# Usage: install-git-hook.sh [--uninstall] [repo-dir]
#        install-git-hook.sh --workspace <dir>   (every opted-in repo one level down)
# Uses git's real hooks dir (honours core.hooksPath and worktrees). An existing pre-push hook
# is kept as pre-push.local and still runs after ours. Safe to run again.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = "--workspace" ]; then
  # Every opted-in repo one level down in a workspace folder, cloned there or symlinked in.
  # shortcut: install only; uninstall each repo by hand.
  ws=${2:?usage: install-git-hook.sh --workspace <dir>}; rc=0
  for d in "$ws"/*/; do
    top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || continue
    [ "$top" = "$(cd "$d" && pwd -P)" ] || continue
    name=$(basename "${d%/}")
    if [ ! -x "$d/.claude/verify.sh" ]; then echo "install-git-hook: skip $name (no .claude/verify.sh)"; continue; fi
    echo "install-git-hook: $name"
    bash "$0" "$d" || rc=1
  done
  exit $rc
fi
uninstall=0
[ "${1:-}" = "--uninstall" ] && { uninstall=1; shift; }
cd "${1:-.}"
hooks=$(git rev-parse --path-format=absolute --git-path hooks)
# A hooks dir inside the work tree (husky's .husky/, a committed hooks/ folder) would leave
# changed files in the repo, and ship-pr refuses to ship a dirty tree.
gitdir=$(git rev-parse --path-format=absolute --git-common-dir)
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
case "$hooks/" in
  "$gitdir"/*) ;;
  *) if [ -n "$top" ] && case "$hooks/" in "$top"/*) true ;; *) false ;; esac; then
       echo "install-git-hook: hooks dir $hooks is inside the repo (husky or core.hooksPath)." >&2
       echo "install-git-hook: installing would change tracked files, so it was not installed." >&2
       echo "install-git-hook: add 'python3 $here/hooks/git-pre-push.py \"\$@\"' to that pre-push hook instead." >&2
       exit 1
     fi ;;
esac
mkdir -p "$hooks"
hook="$hooks/pre-push" marker="agent-loop pre-push"
ours() { [ -f "$hook" ] && grep -q "$marker" "$hook"; }

if [ "$uninstall" = 1 ]; then
  ours || { echo "install-git-hook: agent-loop hook not installed in $hooks"; exit 0; }
  rm -f "$hook" "$hooks/agent-loop-push-guard.py"
  [ -f "$hooks/pre-push.local" ] && mv "$hooks/pre-push.local" "$hook"
  echo "install-git-hook: removed from $hooks"
  exit 0
fi

if [ -e "$hook" ] && ! ours; then
  [ ! -e "$hooks/pre-push.local" ] || { echo "install-git-hook: $hooks/pre-push.local already exists; resolve it by hand" >&2; exit 1; }
  mv "$hook" "$hooks/pre-push.local"
  echo "install-git-hook: kept your existing hook as pre-push.local"
fi
{ head -n 1 "$here/hooks/git-pre-push.py"; echo "# $marker (installed from agent-loop; edit there, not here)"; tail -n +2 "$here/hooks/git-pre-push.py"; } > "$hook"
cp "$here/hooks/push-guard.py" "$hooks/agent-loop-push-guard.py"
chmod +x "$hook"
echo "install-git-hook: installed in $hooks"
