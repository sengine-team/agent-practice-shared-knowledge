#!/usr/bin/env bash
set -euo pipefail

if [[ ${1-} == --adopt ]]; then
  here="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
  exec "$here/bin/agent-knowledge" setup "$@"
fi
printf '%s\n' 'For an existing installation, first run agent-knowledge setup --adopt --dry-run or knowledge-sync/install.sh --adopt --dry-run.' \
  'For a new installation, run ./install.sh --user from the unpacked release.' >&2
[[ ${1-} == --help && $# == 1 ]] || exit 2
