#!/usr/bin/env bash
# Exercise the archive exactly as a recipient would. Use an empty home and local Git transport.
set -euo pipefail
archive=$(realpath "${1:?usage: release-smoke.bash ARCHIVE}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/unpack" "$scratch/home"
tar -xzf "$archive" -C "$scratch/unpack"
releases=("$scratch"/unpack/agent-knowledge-*)
[[ ${#releases[@]} == 1 && -x ${releases[0]}/install.sh ]]
release=${releases[0]}
[[ ! -e $release/.git && ! -e $release/knowledge/facts ]]
# Every script an installer runs or sources must be in the archive.
while read -r name; do
  [[ -f $release/scripts/$name ]] || { echo "release lacks scripts/$name" >&2 && exit 1; }
done < <(grep -ohE '(release/scripts|BASH_SOURCE\[0\]\}"\)(" && pwd\))?)/[a-z][a-z.-]*' "$release/install.sh" "$release"/scripts/* |
  sed 's|.*/||')
if find "$release" -type f \( -name '*.pub' -o -name '*.pem' \) -print -quit | grep . >/dev/null; then
  echo 'release contains deployment key material' >&2
  exit 1
fi

# Discard credentials, config, author overrides, installed launchers and other user-specific state.
env -i HOME="$scratch/home" TMPDIR="$scratch" PATH=/usr/local/bin:/usr/bin:/bin LC_ALL=C \
  GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=file \
  bash -eu -o pipefail -s -- "$release" "$scratch" <<'SMOKE'
release=$1 scratch=$2
export PATH="$HOME/.local/bin:$PATH"
git config --global user.name 'Release Test'
git config --global user.email test@example.invalid
sh "$release/install.sh" --host none --setup
cd "$HOME"
agent-knowledge setup
agent-knowledge doctor
repo="$HOME/.local/share/agent-knowledge/facts"
printf '%s\n' 'The guide is in docs/.' |
  knowledge-remember fact guide-location --writer agent:demo --scope team:sample
hit='guide-location [team:sample]: The guide is in docs/.'
[[ $(knowledge-remember search --scope team:sample guide) == "$hit" ]]
knowledge-remember show guide-location | grep -Fx 'writer: agent:demo'
[[ $(git -C "$repo" rev-list --count HEAD) == 2 ]]
[[ ! -e "$HOME/.ssh" && ! -e "$HOME/.config/systemd" && ! -e "$HOME/.claude" ]]
git init -q --bare -b main "$scratch/remote.git"
git -C "$repo" remote add upstream "$scratch/remote.git"
agent-knowledge setup --sync manual --remote upstream --branch main
knowledge-sync
git clone -q -- "$scratch/remote.git" "$scratch/peer"
[[ $(knowledge-remember --repo "$scratch/peer" search guide) == "$hit" ]]
git -C "$scratch/peer" remote rename origin upstream
printf '%s\n' 'The peer has the guide.' |
  knowledge-remember --repo "$scratch/peer" fact peer-copy --writer agent:peer
knowledge-sync --repo "$scratch/peer"
knowledge-sync
knowledge-remember show peer-copy | grep -Fx 'The peer has the guide.'
[[ $(git -C "$repo" rev-parse HEAD) == "$(git -C "$scratch/peer" rev-parse HEAD)" ]]
mkdir "$scratch/enrollment"
ssh-keygen -q -t ed25519 -N '' -f "$scratch/owner"
cp "$scratch/owner.pub" "$scratch/enrollment/owner.pub"
owner_fingerprint="$(ssh-keygen -l -E sha256 -f "$scratch/owner.pub" | cut -d ' ' -f 2)"
printf 'owner_email=test@example.invalid\nowner_fingerprints=%s\n' "$owner_fingerprint" >"$scratch/server.conf"
"$release/knowledge-server/install-server.sh" --no-account --root "$scratch/server" \
  --keys "$scratch/enrollment" --config "$scratch/server.conf"
[[ -x "$scratch/server/var/lib/knowledge-git/knowledge.git/hooks/pre-receive" ]]
"$release/install.sh" --uninstall --host none
[[ -d "$repo/.git" && -f "$HOME/.config/agent-knowledge/config.json" ]]
for cli in agent-knowledge knowledge-remember knowledge-sync knowledge-review knowledge-auto-approve knowledge-nightly-review; do
  [[ ! -L "$HOME/.local/bin/$cli" ]]
done
SMOKE
echo 'Release archive passed offline setup, fact search, two-clone Git sync, and managed server staging.'
