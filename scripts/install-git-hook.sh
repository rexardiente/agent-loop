#!/usr/bin/env bash
# Install (or remove) agent-loop's git pre-push hook in a repo.
# Usage: install-git-hook.sh [--uninstall] [repo-dir]
# Uses git's real hooks dir (honours core.hooksPath and worktrees). An existing pre-push hook
# is kept as pre-push.local and still runs after ours. Safe to run again.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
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
