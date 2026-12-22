#!/usr/bin/env bash
# Save a user unit that the installer is about to replace or remove.
#
# Usage: scripts/keep-replaced-unit.sh UNIT_PATH SAVE_DIRECTORY [DROP_IN_NAME NEW_UNIT_PATH]
# With a new unit, a KNOWLEDGE_REPO or KNOWLEDGE_CONFIG that a service sets moves to that drop-in,
# unless it exists. Every other line that the new unit lacks is printed.
set -euo pipefail

unit=$1 save=$2 new=${4-}
mkdir -p -- "$save"
copy="$save/${unit##*/}.$(date +%Y%m%d-%H%M%S)"
cp -P -- "$unit" "$copy"
# A link can lose its target later, so keep what it pointed to as well.
if [[ -L $unit && -e $unit ]]; then cp -L -- "$unit" "$copy.content"; fi
[[ -n $new && -e $unit ]] || exit 0
dropin=$unit.d/$3
moved="\"KNOWLEDGE_(REPO|CONFIG)=[^\"]*\"|'KNOWLEDGE_(REPO|CONFIG)=[^']*'|KNOWLEDGE_(REPO|CONFIG)=[^[:space:]\"']+"
if [[ $unit != *.service || -e $dropin ]]; then
  moved='^$'
elif named=$(sed -n 's/^[[:space:]]*Environment=//p' "$unit" | grep -oE "$moved"); then
  mkdir -p -- "${dropin%/*}"
  {
    printf '# Kept from the unit that the installer replaced.\n[Service]\n'
    printf 'Environment=%s\n' "${named//$'\n'/$'\n'Environment=}"
  } >"$dropin"
  printf 'Kept %s in %s\n' "$named" "$dropin"
fi
lost=$(grep -vxF -f "$new" -- "$unit" | sed -E "s/$moved//g; s/[[:space:]]+$//" | grep -vE '^[[:space:]]*(#.*|Environment=)?$') || exit 0
printf 'Not carried over from %s, saved as %s:\n%s\n' "${unit##*/}" "$copy" "$lost"
