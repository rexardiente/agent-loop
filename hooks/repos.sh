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
