#!/usr/bin/env bash
# Publish immutable builds, migrate owned launchers, and retain payloads used by other hosts.
set -euo pipefail
release=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
action=$1 cli=$2 setup=$3
shift 3
selected=("$@")
die() {
  printf 'install: %s\n' "$*" >&2
  exit 1
}

version="$(tr -d '[:space:]' <"$release/VERSION")"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]] || die "invalid VERSION in $release"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
prefix="$data/agent-practices/agent-practice-shared-knowledge"
receipt="${XDG_STATE_HOME:-$HOME/.local/state}/installed-components/agent-knowledge"
markets="$prefix/current"
runtime="$markets/claude/plugins/agent-knowledge/bin"
bin="$HOME/.local/bin"
commands=(agent-knowledge knowledge-remember knowledge-sync knowledge-review knowledge-auto-approve knowledge-nightly-review)
marker=.agent-knowledge-build

umask 077
if [[ $action == uninstall && ! -e $prefix && ! -e $receipt ]]; then exit 0; fi
mkdir -p -- "${prefix%/*}"
exec {lock}<"${prefix%/*}"
flock -x "$lock"
if [[ -e $prefix || -L $prefix ]]; then
  [[ -d $prefix && ! -L $prefix && -f $prefix/.installer ]] || die "unrecognized install directory: $prefix"
fi
legacy=''
if [[ -e $receipt || -L $receipt ]]; then
  [[ -d $receipt && ! -L $receipt ]] || die "unexpected receipt: $receipt"
  # An uninstall keeps only the units it had replaced; that is not an install to take over.
  if [[ ! -e $receipt/stage && ! -e $receipt/source && -d $receipt/approver-jobs-replaced ]]; then
    legacy=''
  elif [[ ! -f $receipt/stage ]]; then
    [[ -f $receipt/source && -f $receipt/version && -f $receipt/commit ]] || die "unrecognized receipt: $receipt"
    legacy="$(<"$receipt/source")"
    [[ $legacy == /* ]] || die "invalid legacy receipt: $receipt"
  elif [[ $(<"$receipt/stage") != "$prefix" ]]; then
    die "receipt belongs to another install directory: $(<"$receipt/stage")"
  elif [[ -f $receipt/legacy-source ]]; then
    legacy=$(<"$receipt/legacy-source")
  fi
fi

owned_link() {
  local name=$1 target
  [[ -L $bin/$name ]] || return 1
  target=$(readlink -- "$bin/$name")
  # A 0.1 release checkout can still own a launcher that a later receipt no longer names.
  [[ $target == "$runtime/$name" || (-n $legacy && $target == "$legacy/knowledge-sync/bin/$name") ||
    $target == "$data/agent-knowledge/"*"/knowledge-sync/bin/$name" ]]
}
if [[ $action == uninstall ]]; then
  for host in "${selected[@]}"; do
    if [[ -f $receipt/host-$host ]]; then "$release/scripts/install-hosts.sh" uninstall "$host" "$markets" "$receipt" {lock}<&- || die "unregistration failed for $host"; fi
  done
  if [[ $cli == true ]]; then "$release/scripts/install-approver-jobs.sh" uninstall "$receipt" {lock}<&- || die 'could not remove the approver timers'; fi
  for name in "${commands[@]}"; do
    if owned_link "$name" && [[ $cli == true ]]; then rm -- "$bin/$name"; fi
  done
  for name in "${commands[@]}"; do if owned_link "$name"; then exit 0; fi; done
  for host in claude codex grok agy; do if [[ -e $receipt/host-$host ]]; then exit 0; fi; done
  for snapshot in "$prefix"/build-*; do
    if [[ ! -L $snapshot && -f $snapshot/$marker ]]; then rm -rf -- "$snapshot"; fi
  done
  if [[ -d $prefix ]]; then
    if [[ -L $markets ]]; then rm -- "$markets"; fi
    rm -f -- "$prefix/.installer"
    rmdir --ignore-fail-on-non-empty -- "$prefix"
  fi
  if [[ -d $receipt ]]; then
    rm -f -- "$receipt"/{source,version,commit,stage,legacy-source}
    rmdir --ignore-fail-on-non-empty -- "$receipt"
  fi
  exit 0
fi

if [[ $cli == true ]]; then
  for name in "${commands[@]}"; do
    if [[ -e $bin/$name || -L $bin/$name ]]; then owned_link "$name" || die "launcher already exists: $bin/$name"; fi
  done
fi
# Installing would send alerts away from the store that an older release was set up to use.
facts=$(
  # shellcheck source=knowledge-sync/lib/config.sh
  source "$release/knowledge-sync/lib/config.sh" && ak_config_resolve --allow-missing 2>/dev/null | jq -r .facts_repo
) || facts=''
if [[ -n $facts ]] && git -C "$facts" config --local --get knowledge.rolloutDir >/dev/null 2>&1 &&
  ! git -C "$facts" config --local --get knowledge.alertCommand >/dev/null; then
  die "$facts sets knowledge.rolloutDir, which is no longer read. Set knowledge.alertCommand there to keep alerts in that store, or unset knowledge.rolloutDir. Nothing was installed."
fi
[[ ! -e $markets || -L $markets ]] || die "unexpected directory at $markets"
# An MCP server that registration would refuse must stop the install before it changes anything.
for host in "${selected[@]}"; do
  "$release/scripts/install-hosts.sh" check "$host" "$markets" "$receipt" {lock}<&- ||
    die "$host registration would fail. Nothing was installed."
done
mkdir -p -- "$prefix"
touch -- "$prefix/.installer"
temp=$(mktemp -d "$prefix/.stage.XXXXXXXX")
trap 'rm -rf -- "$temp"' EXIT
"$release/scripts/build-plugin" --out "$temp/build" >/dev/null
for name in "${commands[@]}"; do
  [[ -x $temp/build/claude/plugins/agent-knowledge/bin/$name ]] || die "missing bundled executable: $name"
done
build=$(<"$temp/build/$marker")
snapshot="build-${build##* }"
if [[ ! -e $prefix/$snapshot ]]; then mv -T -- "$temp/build" "$prefix/$snapshot"; fi
[[ ! -L $prefix/$snapshot && -f $prefix/$snapshot/$marker ]] || die "unrecognized snapshot: $prefix/$snapshot"
ln -s -- "$snapshot" "$temp/current"
mv -Tf -- "$temp/current" "$markets"
if [[ $cli == true ]]; then
  mkdir -p -- "$bin"
  for name in "${commands[@]}"; do ln -sfnT -- "$runtime/$name" "$bin/$name"; done
fi
commit=unknown
if [[ -e $release/.git ]]; then commit=$(git -C "$release" rev-parse HEAD); fi
mkdir -p -- "$receipt"
if [[ -n $legacy ]]; then printf '%s\n' "$legacy" >"$receipt/legacy-source"; fi
printf '%s\n' "$release" >"$receipt/source"
printf '%s\n' "$version" >"$receipt/version"
printf '%s\n' "$commit" >"$receipt/commit"
printf '%s\n' "$prefix" >"$receipt/stage"
if [[ $cli == true ]]; then "$release/scripts/install-approver-jobs.sh" install "$receipt" {lock}<&- || die 'could not install the approver timers'; fi
for host in "${selected[@]}"; do
  "$release/scripts/install-hosts.sh" install "$host" "$markets" "$receipt" {lock}<&- || die "registration failed for $host"
done
if [[ $setup == true ]]; then "$runtime/agent-knowledge" setup {lock}<&- || die 'setup failed'; fi
printf 'Installed shared knowledge in %s\n' "$prefix"

# A machine that synced before and now has sync off keeps every new fact to itself, and
# knowledge-sync still exits 0. Say so, and fail.
[[ $cli == true ]] || exit 0
mode=$(
  # shellcheck source=knowledge-sync/lib/config.sh
  source "$release/knowledge-sync/lib/config.sh" && ak_config_resolve --allow-missing 2>/dev/null | jq -r .sync.mode
) || mode=''
synced=false
[[ ! -e ${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/knowledge-sync.timer ]] || synced=true
[[ ! -e $HOME/.agents/common/.git || -z $(git -C "$HOME/.agents/common" remote 2>/dev/null) ]] || synced=true
if [[ $mode == off && $synced == true ]]; then
  printf 'install: WARNING: sync is off, but this machine synced before. New facts stay on this machine\n' >&2
  printf 'install: until you run: agent-knowledge setup --adopt --sync on-write --transport managed (see docs/install.md)\n' >&2
  exit 3
fi
