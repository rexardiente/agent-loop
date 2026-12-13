#!/usr/bin/env bash
# Optional. Copy to <repo>/.claude/worktree-setup.sh. agent-loop runs it once in each new git
# worktree (a `claude -w` session, a subagent's worktree) before the first check, from the
# worktree folder. AGENT_LOOP_MAIN_CHECKOUT is the main checkout, for files git doesn't track.
set -euo pipefail
main="$AGENT_LOOP_MAIN_CHECKOUT"
# Match the repo's Node version if it needs one (as in verify.sh), e.g. via nvm:
# . "${NVM_DIR:-$HOME/.nvm}/nvm.sh" && nvm use -s 24 >/dev/null
# untracked local config the checks need
for f in .env; do [ -e "$f" ] || [ ! -e "$main/$f" ] || cp "$main/$f" "$f"; done
# dependencies: pnpm's shared store makes this fast after the first time
pnpm install --frozen-lockfile --prefer-offline
