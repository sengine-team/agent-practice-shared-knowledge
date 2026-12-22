#!/usr/bin/env bash
# Copy, upgrade or remove the user units that approve proposals and review them each night.
#
# Usage: scripts/install-approver-jobs.sh install|uninstall RECEIPT_DIRECTORY
# They run only where the approver key is, so one machine approves and one review covers the day.
# Without the key, install changes nothing and leaves any existing unit alone.
# A unit that differs from this release is replaced, even when it links elsewhere. Drop-ins stay.
# Only a timer that was not there before is enabled, so an upgrade keeps a stopped or disabled one
# as it is. A masked unit is never touched. A replaced unit is saved in the receipt directory, and a
# checkout or config that it named moves to a drop-in.
set -euo pipefail

action=$1 receipt=$2/approver-jobs pending=$2/approver-jobs-pending replaced=$2/approver-jobs-replaced
source="$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")/knowledge-sync/systemd"
unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
jobs=(knowledge-auto-approve knowledge-nightly-review)
dropin=10-knowledge-checkout.conf

present() { [[ -e $unit_dir/$1 || -L $unit_dir/$1 ]]; }
changed() { [[ -L $unit_dir/$1 ]] || { present "$1" && ! cmp -s -- "$source/$1" "$unit_dir/$1"; }; }
keep() { "$(dirname -- "${BASH_SOURCE[0]}")/keep-replaced-unit.sh" "$unit_dir/$1" "$replaced" "${@:2}"; }
masked() { [[ -L $unit_dir/$1 && $(readlink -- "$unit_dir/$1") == /dev/null ]]; }

if [[ $action == uninstall ]]; then
  [[ -f $receipt ]] || exit 0
  for job in "${jobs[@]}"; do
    if present "$job.timer" && ! masked "$job.timer"; then systemctl --user disable --now "$job.timer"; fi
    for unit in "$job.service" "$job.timer"; do
      if masked "$unit"; then continue; fi
      if changed "$unit"; then keep "$unit"; fi
      rm -f -- "$unit_dir/$unit"
    done
    rm -f -- "$unit_dir/$job.service.d/$dropin"
    if [[ -d $unit_dir/$job.service.d ]]; then rmdir --ignore-fail-on-non-empty -- "$unit_dir/$job.service.d"; fi
  done
  systemctl --user daemon-reload
  rm -f -- "$receipt" "$pending"
  if [[ -d $replaced ]]; then printf 'Kept the replaced units in %s\n' "$replaced"; fi
  exit 0
fi

[[ -f $HOME/.ssh/id_ed25519_knowledge_approver ]] || exit 0
mkdir -p -- "$unit_dir"
touch -- "$receipt" "$pending"
for job in "${jobs[@]}"; do
  # Record a new timer before copying it, so a failed install still enables it on the next run.
  if ! present "$job.timer"; then printf '%s\n' "$job.timer" >>"$pending"; fi
  for unit in "$job.service" "$job.timer"; do
    if masked "$unit"; then printf 'Left masked: %s\n' "$unit" && continue; fi
    if changed "$unit"; then keep "$unit" "$dropin" "$source/$unit"; elif present "$unit"; then continue; fi
    staged="$(mktemp "$unit_dir/.$unit.XXXXXXXX")"
    install -m 0644 -- "$source/$unit" "$staged"
    mv -fT -- "$staged" "$unit_dir/$unit"
    printf 'Installed %s\n' "$unit_dir/$unit"
  done
done
systemctl --user daemon-reload
new=()
while IFS= read -r timer; do
  if ! masked "$timer" && ! masked "${timer%.timer}.service"; then new+=("$timer"); fi
done < <(sort -u -- "$pending")
if ((${#new[@]})); then systemctl --user enable --now "${new[@]}"; fi
rm -- "$pending"
