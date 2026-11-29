#!/usr/bin/env bash
# Install the knowledge git server: account, bare repo, hooks, authorized_keys.
# Usage: install-server.sh [--root DIR] [--no-account] [--keys DIR] [--config FILE] [--print-plan]
#   --root DIR     prefix every path with DIR (tests run unprivileged this way)
#   --no-account   skip useradd and chown; modes are still applied
#   --keys DIR     read the operator-enrolled public keys from DIR
#   --config FILE  read operator settings from FILE
#   --print-plan   print the ownership plan ("OWNER:GROUP MODE PATH [-R]") and change nothing
#
# Ownership: everything that decides what the account may do is root-owned and not writable by
# the account: its home, .ssh/ and authorized_keys, git-shell-commands/ and knowledge-shell, and
# the repo's hooks/ (hooks and their libraries) and config. The account owns the rest of the bare
# repo (objects, refs, packed-refs, mirror.log) and mirror-key/ for an optional mirror key.
# The repo dir stays account-owned: git refuses to serve a repo its user does not own
# ("dubious ownership") unless safe.directory is set.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=""
account=1
print_plan=0
keys_dir=""
config=""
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

fail() { printf 'install-server: %s\n' "$*" >&2; exit 1; }

[ -n "$config" ] && [ -f "$config" ] && [ -r "$config" ] ||
  fail "supply a readable operator settings file with --config"
[ -n "$keys_dir" ] && [ -d "$keys_dir" ] || fail "supply an enrollment directory with --keys"
[[ -z "$root" || "$root" == /* ]] || fail "--root must be an absolute path"

user=knowledge-git
home=/var/lib/knowledge-git
repo_name=knowledge.git
branch=main
owner_email=""
agent_email=""
approver_email=""
owner_requires_pin=false
allowed_from=""
approver_from=""
declare -A seen_settings=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in '' | '#'*) continue ;; esac
  [[ "$line" == *=* ]] || fail "expected a name=value setting in $config"
  name="${line%%=*}"
  value="${line#*=}"
  case "$name" in
    repo) repo_name="$value" ;;
    user | home | branch | owner_email | agent_email | approver_email | owner_requires_pin | allowed_from | approver_from)
      printf -v "$name" '%s' "$value" ;;
    *) fail "unknown setting in $config: $name" ;;
  esac
  [ -z "${seen_settings[$name]-}" ] || fail "$name is set more than once in $config"
  seen_settings[$name]=1
done <"$config"

[[ "$user" =~ ^[a-z_][a-z0-9_-]*$ && "$user" != root ]] || fail "invalid service account name"
[[ "$home" =~ ^(/[A-Za-z0-9._-]+)+$ ]] || fail "home must be an absolute path"
case "$home/" in */./* | */../*) fail "home cannot contain . or .. components" ;; esac
[[ "$repo_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*[.]git$ ]] || fail "repo must be a basename ending in .git"
case "$branch" in -* | HEAD | @ | conflict/*) fail "invalid managed branch" ;; esac
git check-ref-format "refs/heads/$branch" || fail "invalid managed branch"
email_pattern='^[^[:space:]@<>]+@[^[:space:]@<>]+$'
[[ "$owner_email" =~ $email_pattern ]] || fail "owner_email must be a Git commit email"
[[ -z "$agent_email" || "$agent_email" =~ $email_pattern ]] || fail "invalid agent_email"
[[ -z "$approver_email" || "$approver_email" =~ $email_pattern ]] || fail "invalid approver_email"
case "$owner_requires_pin" in true | false) ;; *) fail "owner_requires_pin must be true or false" ;; esac
addresses='^[0-9a-fA-F.:/]+(,[0-9a-fA-F.:/]+)*$'
[[ -z "$allowed_from" || "$allowed_from" =~ $addresses ]] || fail "allowed_from needs IP addresses or CIDRs"
[[ -z "$approver_from" || "$approver_from" =~ $addresses ]] || fail "approver_from needs IP addresses or CIDRs"

repo="$root$home/$repo_name"
ssh_dir="$root$home/.ssh"
mirror_dir="$root$home/mirror-key"
hook_libs=(fact-check.sh agent-paths.sh secret-scan.sh proposal.sh)

# Finish parsing and validating enrollment before changing the installation.
shopt -s nullglob
key_lines=()
declare -A enrolled=()
for pub in "$keys_dir"/*.pub; do
  name="$(basename "$pub" .pub)"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail "bad key file name: $name.pub"
  host="$name"
  restriction="$allowed_from"
  case "$name" in
    owner) role=owner ;;
    approver-*)
      role=approver
      host="${name#approver-}"
      restriction="$approver_from"
      [ -n "$restriction" ] || fail "approver key $name.pub needs approver_from in server.conf"
      ;;
    *) role=agent ;;
  esac
  [[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail "bad host in $name.pub"
  if ! read -r type blob _ <"$pub" && [ -z "$blob" ]; then
    fail "could not read $name.pub"
  fi
  case "$type" in
    ssh-ed25519 | sk-ssh-ed25519@openssh.com | ecdsa-sha2-nistp256 | sk-ecdsa-sha2-nistp256@openssh.com | ssh-rsa) ;;
    *) fail "$name.pub does not start with a known key type" ;;
  esac
  [[ "$blob" =~ ^[A-Za-z0-9+/]+=*$ ]] || fail "invalid public key in $name.pub"
  [ -z "${enrolled[$blob]-}" ] || fail "duplicate public key in $name.pub"
  enrolled[$blob]=1
  options=restrict
  if [ -n "$restriction" ]; then options+=",from=\"$restriction\""; fi
  if [ "$role" = owner ] && [ "$owner_requires_pin" = true ]; then
    case "$type" in
      sk-*) options+=,verify-required ;;
      *) fail "owner_requires_pin=true needs a security key (sk-*) in owner.pub" ;;
    esac
  fi
  printf -v line '%s,command="knowledge-shell %s %s %s" %s %s' "$options" "$role" "$host" "$repo_name" "$type" "$blob"
  key_lines+=("$line")
done
[ "${#key_lines[@]}" -gt 0 ] || fail "no *.pub keys found in $keys_dir"

# ownership_plan: one "OWNER:GROUP MODE PATH [-R]" line per entry, applied in order, so a later
# line overrides an earlier -R. MODE "-" leaves the mode alone; -R chowns the whole tree (the mode
# applies to PATH only).
ownership_plan() {
  local acct="$user:$user" f
  printf '%s\t%s\t%s\n' root:root 0755 "$root$home"
  printf '%s\t%s\t%s\n' root:root 0755 "$ssh_dir"
  printf '%s\t%s\t%s\n' root:root 0644 "$ssh_dir/authorized_keys"
  printf '%s\t%s\t%s\n' root:root 0755 "$root$home/git-shell-commands"
  printf '%s\t%s\t%s\n' root:root 0755 "$root$home/git-shell-commands/knowledge-shell"
  printf '%s\t%s\t%s\t%s\n' "$acct" 0755 "$repo" -R
  printf '%s\t%s\t%s\t%s\n' root:root 0755 "$repo/hooks" -R
  for f in pre-receive post-receive; do
    printf '%s\t%s\t%s\n' root:root 0755 "$repo/hooks/$f"
  done
  for f in "${hook_libs[@]}"; do
    printf '%s\t%s\t%s\n' root:root 0644 "$repo/hooks/$f"
  done
  printf '%s\t%s\t%s\n' root:root 0644 "$repo/config"
  printf '%s\t%s\t%s\n' "$acct" 0700 "$mirror_dir"
}

if [ "$print_plan" = 1 ]; then
  ownership_plan | tr '\t' ' '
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
if [ ! -e "$repo" ]; then
  git init -q --bare -b "$branch" "$repo"
else
  if [ "$(git -c "safe.directory=$repo" --git-dir="$repo" rev-parse --is-bare-repository)" != true ]; then
    fail "$repo is not a bare Git repository"
  fi
  git -c "safe.directory=$repo" --git-dir="$repo" symbolic-ref HEAD "refs/heads/$branch"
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
printf '%s\n' "${key_lines[@]}" >"$tmp"

repo_config="$repo/config"
git config --file "$repo_config" knowledge.branch "$branch"
git config --file "$repo_config" knowledge.ownerEmail "$owner_email"
git config --file "$repo_config" knowledge.agentEmail "${agent_email:-$owner_email}"
git config --file "$repo_config" knowledge.approverEmail "${approver_email:-$owner_email}"
chmod 644 "$tmp"
mv "$tmp" "$ssh_dir/authorized_keys"

# Apply the plan: ownership only with an account, modes always.
while IFS=$'\t' read -r owner mode path recurse; do
  [ -e "$path" ] || continue
  if [ "$account" = 1 ]; then
    if [ "$recurse" = -R ]; then chown -R "$owner" "$path"; else chown "$owner" "$path"; fi
  fi
  [ "$mode" = - ] || chmod "$mode" "$path"
done < <(ownership_plan)

printf 'Knowledge server installed at %s\n' "$repo"
