#!/usr/bin/env bash
# Run a command (the repo's checks) without letting it take over the machine.
#   1. One check run at a time per machine: parallel agent sessions queue instead of stacking.
#   2. Low CPU priority (nice), so the desktop and other services stay responsive.
#   3. Worker/heap caps exported for verify.sh to use: AGENT_LOOP_CPUS (half the cores),
#      AGENT_LOOP_HEAP_MB (a quarter of RAM, max 4096).
#   4. Linux with systemd: hard caps via a transient scope (CPU 50%, RAM 50%).
#      macOS has no per-process RAM cap; there the worker and heap caps are what hold.
# Usage: run-limited.sh <command> [args...]
set -u

if [ "$(uname)" = Darwin ]; then
  cores=$(sysctl -n hw.ncpu); mem_mb=$(( $(sysctl -n hw.memsize) / 1048576 ))
else
  cores=$(nproc); mem_mb=$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 ))
fi
half=$(( cores / 2 )); [ "$half" -ge 1 ] || half=1
heap=$(( mem_mb / 4 )); [ "$heap" -le 4096 ] || heap=4096
export AGENT_LOOP_CPUS=${AGENT_LOOP_CPUS:-$half}
export AGENT_LOOP_HEAP_MB=${AGENT_LOOP_HEAP_MB:-$heap}

lock="${TMPDIR:-/tmp}/agent-loop-run.lock"
wait_max=${AGENT_LOOP_LOCK_WAIT:-900}
waited=0
until mkdir "$lock" 2>/dev/null; do
  holder=$(cat "$lock/pid" 2>/dev/null || true)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
    rm -rf "$lock"; continue  # holder died without cleaning up
  fi
  if [ "$waited" -ge "$wait_max" ]; then
    echo "agent-loop: another check run held the lock for ${wait_max}s; giving up" >&2
    exit 75
  fi
  [ "$waited" -eq 0 ] && echo "agent-loop: waiting for another check run to finish..." >&2
  sleep 3; waited=$(( waited + 3 ))
done
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT

if [ "$(uname)" != Darwin ] && command -v systemd-run >/dev/null 2>&1 \
   && systemd-run --user --scope --quiet true >/dev/null 2>&1; then
  systemd-run --user --scope --quiet \
    -p CPUQuota="$(( cores * 50 ))%" -p MemoryMax="$(( mem_mb / 2 ))M" \
    nice -n 10 "$@"
else
  nice -n 10 "$@"
fi
