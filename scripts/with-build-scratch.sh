#!/usr/bin/env bash
set -euo pipefail

if [[ ! -v BUILD_SCRATCH_ROOT ]]; then
  exec "$@"
fi

root=$(realpath -m -- "${BUILD_SCRATCH_ROOT:?Set BUILD_SCRATCH_ROOT to a writable directory}")
run=$(mktemp -d -- "$root/agent-knowledge.XXXXXXXX") || {
  printf 'Cannot create build scratch under %s. BUILD_SCRATCH_ROOT must exist and be writable.\n' "$root" >&2
  exit 1
}
export TMPDIR="$run"
# Nested recipes share this run. Only the outer flock process holds the lock.
unset BUILD_SCRATCH_ROOT
export JUST_NO_DOTENV=1
printf 'Build scratch: %s\n' "$run" >&2
exec flock --exclusive --close -- "$run" sh -ec ": > \"\$1/.build-scratch-run\"; shift; exec \"\$@\"" sh "$run" "$@"
