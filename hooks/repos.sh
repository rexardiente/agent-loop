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
  local root=$1 gd cd state ws
  ws=$(setup_file "$root" worktree-setup.sh)
  [ -e "$ws" ] || return 0
  gd=$(git -C "$root" rev-parse --absolute-git-dir)
  cd=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)
  [ "$gd" != "$cd" ] || return 0                      # the main checkout: nothing to set up
  state=$(state_dir "$root")
  # Rerun when the setup script or a dependency file changes (a rebase can bring a new lockfile).
  local key; key=$( { cat "$ws"
      git -C "$root" ls-files -s -- '*package.json' '*package-lock.json' '*pnpm-lock.yaml' '*yarn.lock' \
        '*bun.lock*' '*Gemfile.lock' '*poetry.lock' '*uv.lock' '*Cargo.lock' '*go.sum' '*composer.lock' '*requirements*.txt'
    } | shasum | cut -d' ' -f1 )
  [ "$(cat "$state/setup-done" 2>/dev/null)" = "$key" ] && return 0
  # Package installs are heavy: same one-at-a-time, low-priority limiter as the checks.
  (cd "$root" && AGENT_LOOP_MAIN_CHECKOUT="$(dirname "$cd")" \
     bash "$(dirname "${BASH_SOURCE[0]}")/run-limited.sh" bash "$ws") || return 1
  echo "$key" > "$state/setup-done"
}

# What an agent needs from a failed check run: likely causes from above the tail (a long test run
# pushes an earlier lint failure out of view), the tail, and where the full output is.
failure_output() { # state output tail_lines
  local file="$1/last-check.log" total
  printf '%s\n' "$2" > "$file"
  total=$(wc -l < "$file")
  # One awk, not grep | head: ship-pr runs with pipefail, where head closing early would kill it.
  awk -v cut="$(( total - $3 ))" '
    NR > cut || n >= 20 { next }
    { l = tolower($0) }
    l ~ /✓|√|^ *pass |(^|[^0-9])0 (errors?|fail)/ { next }
    l ~ /(^|[^a-z])(errors?|fail(ed|ure|ures|ing)?|fatal|exception|panic)([^a-z]|$)|✗|✖|✕|×|^==|^baseline:|^new:/ {
      if (!n++) print "Possible causes earlier in the output:"
      print "  " NR ": " substr($0, 1, 300)
    }' "$file"
  echo "Last $3 lines:"
  tail -n "$3" "$file"
  echo "Full output: $file"
}

# One line per gate run, for the tune-repo skill: epoch, result, seconds, session, fingerprint,
# first error-looking line. Kept to the last 1000 runs.
gate_log() { # state result start_epoch session fingerprint output
  local log="$1/log" err
  err=$(printf '%s\n' "$6" | grep -m1 -iE 'error|fail|✗|×' | tr '\t' ' ' | cut -c1-200)
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$2" "$(( $(date +%s) - $3 ))" "${4:-}" "${5%% *}" "$err" >> "$log"
  if [ "$(wc -l < "$log")" -gt 2000 ]; then tail -n 1000 "$log" > "$log.tmp" && mv "$log.tmp" "$log"; fi
}

# ship-pr's risky-path match, shared with onboard-repo's coverage check: bash [[ == ]] lets *
# cross "/"; "**/x" also matches a root-level "x".
path_matches() { # file pattern
  [[ $1 == $2 ]] && return 0
  [[ $2 == '**/'* && $1 == ${2#'**/'} ]] && return 0
  return 1
}

# Size limits above which ship-pr hands a PR to a person: env, then .claude/size-limits
# (lines "files=N" / "lines=N"), then 30 / 400.
size_limit() { # repo_root files|lines
  local env v
  env=$( [ "$2" = files ] && echo "${AGENT_LOOP_MAX_FILES:-}" || echo "${AGENT_LOOP_MAX_LINES:-}" )
  [ -n "$env" ] && { echo "$env"; return; }
  v=$(sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$(setup_file "$1" size-limits)" 2>/dev/null | tail -1)
  echo "${v:-$( [ "$2" = files ] && echo 30 || echo 400 )}"
}

# A repo's .claude/<name>. A worktree without it uses the main checkout's: a local-only setup
# (git-ignored .claude/) never reaches worktrees.
setup_file() { # repo_root name
  local f="$1/.claude/$2" common
  if [ ! -e "$f" ] && common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
     && [ -e "$(dirname "$common")/.claude/$2" ]; then f="$(dirname "$common")/.claude/$2"; fi
  echo "$f"
}

# Written by onboard-repo's prove.sh --register for a local-only setup: the repo stays opted in to
# the guards even if verify.sh goes, and session start warns about missing setup files.
setup_marker() { echo "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/agent-loop/setup"; }
