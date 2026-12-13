# Sourced by verify-gate.sh and session-baseline.sh.

# Repos a session at $1 covers: the repo $1 is in (if any), plus every independent repo one
# level down, cloned or symlinked in. A workspace root may itself be a repo holding linked repos.
# Prints one path per line; linked repos keep their link path so reports use the workspace name.
list_repos() {
  local base=$1 top d sub own=
  if own=$(git -C "$base" rev-parse --show-toplevel 2>/dev/null); then echo "$own"; fi
  for d in "$base"/*/; do
    sub=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || continue
    [ "$sub" = "$own" ] && continue                      # a folder of the root repo, not a repo
    [ "$sub" = "$(cd "$d" && pwd -P)" ] || continue      # inside some other repo, not its root
    echo "${d%/}"
  done
}

# Changes the gate cares about: HEAD, tracked diff and untracked files.
fingerprint() {
  { git -C "$1" rev-parse HEAD 2>/dev/null
    git -C "$1" diff HEAD 2>/dev/null
    (cd "$1" && git ls-files -o --exclude-standard -z | xargs -0 shasum 2>/dev/null)
  } | shasum | cut -d' ' -f1
}

state_dir() { local s; s="$(git -C "$1" rev-parse --absolute-git-dir)/agent-loop"; mkdir -p "$s"; echo "$s"; }

# Keep Claude Code's session worktrees (claude -w -> <repo>/.claude/worktrees/) out of git status
# in every checkout, without a commit: the repo's local exclude file is shared by its worktrees.
exclude_worktrees() {
  local ex; ex="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
  mkdir -p "$(dirname "$ex")"
  grep -qxF '.claude/worktrees/' "$ex" 2>/dev/null || echo '.claude/worktrees/' >> "$ex"
}

# A linked worktree (claude -w, a subagent's worktree) starts without node_modules, .env etc.
# Runs the repo's .claude/worktree-setup.sh in the worktree (again when it or a dependency file
# changes), with
# AGENT_LOOP_MAIN_CHECKOUT pointing at the main checkout (to copy .env and the like).
# Returns the script's status; output goes to stdout/stderr for the caller to report.
ensure_setup() {
  local root=$1 gd cd state
  [ -e "$root/.claude/worktree-setup.sh" ] || return 0
  gd=$(git -C "$root" rev-parse --absolute-git-dir)
  cd=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)
  [ "$gd" != "$cd" ] || return 0                      # the main checkout: nothing to set up
  state=$(state_dir "$root")
  # Rerun when the setup script or a dependency file changes (a rebase can bring a new lockfile).
  local key; key=$( { cat "$root/.claude/worktree-setup.sh"
      git -C "$root" ls-files -s -- '*package.json' '*package-lock.json' '*pnpm-lock.yaml' '*yarn.lock' \
        '*bun.lock*' '*Gemfile.lock' '*poetry.lock' '*uv.lock' '*Cargo.lock' '*go.sum' '*composer.lock' '*requirements*.txt'
    } | shasum | cut -d' ' -f1 )
  [ "$(cat "$state/setup-done" 2>/dev/null)" = "$key" ] && return 0
  # Package installs are heavy: same one-at-a-time, low-priority limiter as the checks.
  (cd "$root" && AGENT_LOOP_MAIN_CHECKOUT="$(dirname "$cd")" \
     bash "$(dirname "${BASH_SOURCE[0]}")/run-limited.sh" bash .claude/worktree-setup.sh) || return 1
  echo "$key" > "$state/setup-done"
}
