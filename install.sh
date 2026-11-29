#!/usr/bin/env bash
set -euo pipefail

die() {
  printf 'install: %s\n' "$*" >&2
  exit 1
}

if [[ ${1-} == --help && $# == 1 ]]; then
  printf 'Usage: ./install.sh --user\nKeep the unpacked release at its current location for the installed launchers.\n'
  exit 0
fi
if [[ ${1-} != --user || $# != 1 ]]; then
  printf 'Usage: ./install.sh --user\n' >&2
  exit 2
fi
for tool in git jq flock; do
  command -v "$tool" >/dev/null || die "missing required tool: $tool"
done
release="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
version="$(tr -d '[:space:]' <"$release/VERSION")" || die "cannot read $release/VERSION"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]] || die "invalid VERSION in $release"
bin="$HOME/.local/bin"
receipt="${XDG_STATE_HOME:-$HOME/.local/state}/installed-components/agent-knowledge"
commands=(agent-knowledge knowledge-remember knowledge-sync knowledge-review)
for name in "${commands[@]}"; do
  source_path="$release/knowledge-sync/bin/$name"
  [[ -x $source_path ]] || die "missing executable $source_path"
  dest="$bin/$name"
  if [[ -e $dest || -L $dest ]]; then
    [[ -L $dest && "$(readlink -f -- "$dest")" == "$source_path" ]] ||
      die "$dest already exists. Save and move the existing launcher before cutover."
  fi
done
client_libs=(config.sh config.jq adopt.sh alert.sh local-store.sh local-diagnostics.sh git-checkout.sh review-git.sh sync-git.sh sync-managed.sh
  knowledge-remember-{read,write,fact,proposal}.sh)
for lib in "${client_libs[@]}"; do
  [[ -r "$release/knowledge-sync/lib/$lib" ]] || die "missing knowledge-sync/lib/$lib"
done
for lib in agent-paths.sh fact-check.sh secret-scan.sh proposal.sh; do
  [[ -r "$release/knowledge-server/lib/$lib" ]] || die "missing knowledge-server/lib/$lib"
done

commit=unknown
# An archive can also be unpacked inside an unrelated repository.
if [[ -e "$release/.git" ]]; then
  commit="$(git -C "$release" rev-parse HEAD)" || die "cannot read the release commit"
fi
receipt_field_matches() {
  local path="$receipt/$1" expected="$2"
  [[ -f $path && "$(<"$path")" == "$expected" ]]
}
if [[ -e $receipt || -L $receipt ]]; then
  mismatch="$receipt already exists. Save and move the previous receipt before cutover."
  [[ -d $receipt && ! -L $receipt ]] || die "$mismatch"
  receipt_field_matches source "$release" || die "$mismatch"
  receipt_field_matches version "$version" || die "$mismatch"
  receipt_field_matches commit "$commit" || die "$mismatch"
fi
umask 077
mkdir -p -- "$bin" "${receipt%/*}"
staged=
trap 'if [[ -n $staged ]]; then rm -rf -- "$staged"; fi' EXIT
if [[ ! -d $receipt ]]; then
  staged="$(mktemp -d "${receipt%/*}/.agent-knowledge.XXXXXX")"
  printf '%s\n' "$release" >"$staged/source"
  printf '%s\n' "$version" >"$staged/version"
  printf '%s\n' "$commit" >"$staged/commit"
fi
for name in "${commands[@]}"; do
  dest="$bin/$name"
  if [[ ! -L $dest || "$(readlink -f -- "$dest")" != "$release/knowledge-sync/bin/$name" ]]; then
    ln -sT -- "$release/knowledge-sync/bin/$name" "$dest" || die "cannot install $dest"
  fi
done
if [[ -n $staged ]]; then
  mv -T -- "$staged" "$receipt" || die "cannot write $receipt"
  staged=
fi
printf 'Installed local commands in %s. Run agent-knowledge setup.\n' "$bin"
