#!/usr/bin/env bash
set -euo pipefail

runner="$(cd "$(dirname "$0")/../scripts" && pwd)/with-build-scratch.sh"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export BUILD_SCRATCH_ROOT="$work/scratch disk"
mkdir -- "$BUILD_SCRATCH_ROOT"

first=$(
  "$runner" bash -eu -s -- "$runner" <<'PROBE'
[[ $(stat -c %a "$TMPDIR") == 700 ]]
rc=0
flock -n -E 73 "$TMPDIR" true || rc=$?
[[ $rc == 73 ]]
[[ $("$1" printenv TMPDIR) == "$TMPDIR" ]]
mktemp
PROBE
)
[[ -f $first && ${first%/*/*} == "$BUILD_SCRATCH_ROOT" ]]
flock -n "${first%/*}" true
second=$("$runner" printenv TMPDIR)
[[ -d $second && ${second%/*} == "$BUILD_SCRATCH_ROOT" && $second != "${first%/*}" ]]

[[ $(env -u BUILD_SCRATCH_ROOT TMPDIR="$work" "$runner" printenv TMPDIR) == "$work" ]]
if BUILD_SCRATCH_ROOT="$work/missing" "$runner" true 2>"$work/error"; then exit 1; fi
grep -Fq 'BUILD_SCRATCH_ROOT' "$work/error"
