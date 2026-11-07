#!/usr/bin/env bash
# Install the knowledge git server: account, bare repo, hooks, authorized_keys.
# Usage: install-server.sh [--root DIR] [--no-account] [--keys DIR] [--config FILE] [--print-plan]
#   --root DIR     prefix every path with DIR (tests run unprivileged this way)
#   --no-account   skip useradd and chown; modes are still applied
#   --keys DIR     read *.pub from DIR (default: keys/ beside this script)
#   --config FILE  read settings from FILE (default: server.conf beside this script; missing = defaults)
#   --print-plan   print the ownership plan ("OWNER:GROUP MODE PATH [-R]") and change nothing
#
# Ownership: everything that decides what the account may do is root-owned and not writable by
# the account: its home, .ssh/ and authorized_keys, git-shell-commands/ and knowledge-shell, and
# the repo's hooks/ (hooks and their libraries) and config. The account owns the rest of the bare
# repo (objects, refs, packed-refs, mirror.log) and mirror-key/ for the GitHub deploy key.
# The repo dir stays account-owned: git refuses to serve a repo its user does not own
# ("dubious ownership") unless safe.directory is set.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=""
account=1
print_plan=0
keys_dir="$here/keys"
config="$here/server.conf"
while [ $# -gt 0 ]; do
  case "$1" in
    --root) root="${2:?--root needs a directory}"; shift 2 ;;
    --no-account) account=0; shift ;;
    --keys) keys_dir="${2:?--keys needs a directory}"; shift 2 ;;
    --config) config="${2:?--config needs a file}"; shift 2 ;;
    --print-plan) print_plan=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

user=knowledge-git
home=/var/lib/knowledge-git
repo_name=machine-configuration-common.git
repo="$root$home/$repo_name"
ssh_dir="$root$home/.ssh"
mirror_dir="$root$home/mirror-key"
hook_libs=(fact-check.sh agent-paths.sh secret-scan.sh proposal.sh)

# ownership_plan: one "OWNER:GROUP MODE PATH [-R]" line per entry, applied in order, so a later
# line overrides an earlier -R. MODE "-" leaves the mode alone; -R chowns the whole tree (the mode
# applies to PATH only).
ownership_plan() {
  local acct="$user:$user" f
  printf '%s %s %s\n' root:root 0755 "$root$home"
  printf '%s %s %s\n' root:root 0755 "$ssh_dir"
  printf '%s %s %s\n' root:root 0644 "$ssh_dir/authorized_keys"
  printf '%s %s %s\n' root:root 0755 "$root$home/git-shell-commands"
  printf '%s %s %s\n' root:root 0755 "$root$home/git-shell-commands/knowledge-shell"
  printf '%s %s %s %s\n' "$acct" 0755 "$repo" -R
  printf '%s %s %s %s\n' root:root 0755 "$repo/hooks" -R
  for f in pre-receive post-receive; do
    printf '%s %s %s\n' root:root 0755 "$repo/hooks/$f"
  done
  for f in "${hook_libs[@]}"; do
    printf '%s %s %s\n' root:root 0644 "$repo/hooks/$f"
  done
  printf '%s %s %s\n' root:root 0644 "$repo/config"
  printf '%s %s %s\n' "$acct" 0700 "$mirror_dir"
}

if [ "$print_plan" = 1 ]; then
  ownership_plan
  exit 0
fi

if [ "$account" = 1 ]; then
  if ! id "$user" >/dev/null 2>&1; then
    # No --create-home: the home is created below, root-owned, without skeleton files.
    useradd --system --home-dir "$home" --no-create-home --shell /usr/bin/git-shell "$user"
  else
    # The shell and home decide what the account can do; a rerun puts them back.
    usermod --home "$home" --shell /usr/bin/git-shell "$user"
  fi
fi

mkdir -p "$root$home"
if [ ! -d "$repo" ]; then
  git init -q --bare -b main "$repo"
fi

for f in pre-receive post-receive; do
  install -m 755 "$here/hooks/$f" "$repo/hooks/$f"
done
for f in "${hook_libs[@]}"; do
  install -m 644 "$here/lib/$f" "$repo/hooks/$f"
done

mkdir -p "$root$home/git-shell-commands"
install -m 755 "$here/git-shell-commands/knowledge-shell" "$root$home/git-shell-commands/knowledge-shell"
mkdir -p "$mirror_dir"

mkdir -p "$ssh_dir"
tmp="$(mktemp "$ssh_dir/authorized_keys.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
fail() { echo "install-server: $*" >&2; exit 1; }

# Settings: "name=value" lines; blank lines and # comments are skipped.
owner_requires_pin=false
approver_from=""
if [ -f "$config" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '' | '#'*) continue ;; esac
    case "${line%%=*}" in
      owner_requires_pin) owner_requires_pin="${line#*=}" ;;
      approver_from) approver_from="${line#*=}" ;;
      *) fail "unknown setting in $config: ${line%%=*}" ;;
    esac
  done <"$config"
fi
case "$owner_requires_pin" in true | false) ;; *) fail "owner_requires_pin must be true or false" ;; esac

shopt -s nullglob
count=0
for pub in "$keys_dir"/*.pub; do
  name="$(basename "$pub" .pub)"
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail "bad key file name: $name.pub"
  host="$name"
  if [ "$name" = owner ]; then
    role=owner
  elif [[ "$name" == approver-* ]]; then
    role=approver
    host="${name#approver-}"
  else
    role=agent
  fi
  key="$(head -n 1 "$pub")"
  case "${key%% *}" in
    ssh-ed25519 | sk-ssh-ed25519@openssh.com | ecdsa-sha2-nistp256 | sk-ecdsa-sha2-nistp256@openssh.com | ssh-rsa) ;;
    *) fail "$name.pub does not start with a known key type" ;;
  esac
  options=restrict
  if [ "$role" = approver ]; then
    # An approver key needs no touch, so it is accepted only from the address that holds it.
    [[ "$approver_from" =~ ^[0-9.,]+$ ]] || fail "approver key $name.pub needs approver_from=<address> in server.conf"
    options="restrict,from=\"$approver_from\""
  fi
  if [ "$role" = owner ] && [ "$owner_requires_pin" = true ]; then
    # verify-required only means something for FIDO keys; refuse rather than silently not ask.
    case "${key%% *}" in
      sk-*) options=restrict,verify-required ;;
      *) fail "owner_requires_pin=true needs a security key (sk-*) in owner.pub" ;;
    esac
  fi
  printf '%s,command="knowledge-shell %s %s" %s\n' "$options" "$role" "$host" "$key" >>"$tmp"
  count=$((count + 1))
done
[ "$count" -gt 0 ] || fail "no *.pub keys found in $keys_dir"
chmod 644 "$tmp"
mv "$tmp" "$ssh_dir/authorized_keys"

# Apply the plan: ownership only with an account, modes always.
while read -r owner mode path recurse; do
  [ -e "$path" ] || continue
  if [ "$account" = 1 ]; then
    if [ "$recurse" = -R ]; then chown -R "$owner" "$path"; else chown "$owner" "$path"; fi
  fi
  [ "$mode" = - ] || chmod "$mode" "$path"
done < <(ownership_plan)

echo "knowledge server installed at $repo"
echo "GitHub mirror: put the deploy key in $home/mirror-key/ (owned by $user) and set"
# git config --file: as root, git -C refuses this repo, which the account owns.
echo "  git config --file $home/$repo_name/config core.sshCommand 'ssh -i $home/mirror-key/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=$home/mirror-key/known_hosts'"
