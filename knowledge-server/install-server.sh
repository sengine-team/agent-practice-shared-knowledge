#!/usr/bin/env bash
# Install the knowledge git server: account, bare repo, hooks, authorized_keys.
# Usage: install-server.sh [--root DIR] [--no-account] [--keys DIR] [--config FILE] [--print-plan]
#   --root DIR     prefix installation paths with DIR for staging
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
if [[ -n "$root" ]]; then
  root="$(realpath -m -- "$root")" || fail "could not resolve --root"
  [[ "$root" != / ]] || root=""
fi

# shellcheck source=knowledge-server/setup/settings.sh
. "$here/setup/settings.sh"
# shellcheck source=knowledge-server/setup/enrollment.sh
. "$here/setup/enrollment.sh"

# Complete validation before changing the account, repository, or authorization file.
if [[ -z "$root" || ( "$EUID" == 0 && "$print_plan" == 0 ) ]]; then
  config="$(realpath -e -- "$config")" || fail "could not resolve --config"
  require_root_settings "$config"
fi
read_server_settings "$config"

repo="$root$home/$repo_name"
ssh_dir="$root$home/.ssh"
if [[ -n "$root" ]]; then
  staged_ssh="$(realpath -m -- "$ssh_dir")" || fail "could not resolve staged SSH directory"
  live_ssh="$(realpath -m -- "$home/.ssh")" || fail "could not resolve live SSH directory"
  [[ "$staged_ssh" == "$root/"* && "$staged_ssh" != "$live_ssh" ]] ||
    fail "staged SSH directory must stay under --root and differ from the live SSH directory"
fi
authorized_keys="$(compile_authorized_keys "$keys_dir" "$repo_name" "$allowed_from" \
  "$approver_from" "$owner_requires_pin" "$owner_fingerprints")"
mirror_dir="$root$home/mirror-key"
hook_scripts=(pre-receive post-receive)
hook_support=(receive-policy.sh)
hook_libs=(fact-check.sh fact-imperative.sh agent-paths.sh secret-scan.sh proposal.sh)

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
  for f in "${hook_scripts[@]}"; do
    printf '%s\t%s\t%s\n' root:root 0755 "$repo/hooks/$f"
  done
  for f in "${hook_libs[@]}" "${hook_support[@]}"; do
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
  # Refuse to point HEAD away from a branch that holds commits to one that does not, such as a
  # server.conf still saying main after the repo's branch was renamed to master.
  current="$(git -c "safe.directory=$repo" --git-dir="$repo" symbolic-ref --short -q HEAD)" || current=""
  if [ -n "$current" ] && [ "$current" != "$branch" ] &&
    git -c "safe.directory=$repo" --git-dir="$repo" rev-parse -q --verify "refs/heads/$current" >/dev/null &&
    ! git -c "safe.directory=$repo" --git-dir="$repo" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
    fail "$repo is on branch $current and has no $branch; set branch=$current in the settings file"
  fi
  git -c "safe.directory=$repo" --git-dir="$repo" symbolic-ref HEAD "refs/heads/$branch"
fi

for f in "${hook_scripts[@]}"; do
  install -m 755 "$here/hooks/$f" "$repo/hooks/$f"
done
for f in "${hook_support[@]}"; do
  install -m 644 "$here/hooks/$f" "$repo/hooks/$f"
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
printf '%s\n' "$authorized_keys" >"$tmp"

repo_config="$repo/config"
git config --file "$repo_config" knowledge.branch "$branch"
git config --file "$repo_config" knowledge.ownerEmail "$owner_email"
git config --file "$repo_config" knowledge.agentEmail "$agent_email"
git config --file "$repo_config" knowledge.approverEmail "$approver_email"

# Apply the plan: ownership only with an account, modes always.
while IFS=$'\t' read -r owner mode path recurse; do
  [[ "$path" != "$ssh_dir/authorized_keys" ]] || path="$tmp"
  [ -e "$path" ] || continue
  if [ "$account" = 1 ]; then
    if [ "$recurse" = -R ]; then chown -R "$owner" "$path"; else chown "$owner" "$path"; fi
  fi
  [ "$mode" = - ] || chmod "$mode" "$path"
done < <(ownership_plan)
mv -T -- "$tmp" "$ssh_dir/authorized_keys"

printf 'Knowledge server installed at %s\n' "$repo"
