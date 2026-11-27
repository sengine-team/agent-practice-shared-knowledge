#!/usr/bin/env bash
# Install the knowledge-sync client for the current user. Idempotent.
#
# Links the binaries into ~/.local/bin, installs and enables the 5-minute timer, adds a Claude Code
# SessionStart hook, sets the repo-local git identity and ssh key, and records a receipt.
# Environment: KNOWLEDGE_REPO (the facts repo to configure; default: where ~/.agents/common points;
#              exit 2 if neither exists),
#              KNOWLEDGE_HOSTNAME (default: $(hostname)).
#              KNOWLEDGE_ROLLOUT_DIR (optional: the update-rollout checkout whose alert store
#              knowledge-sync alerts go to; recorded as git config knowledge.rolloutDir).
set -euo pipefail

# Every external tool this script or the installed hook runs, checked before any write.
missing=0
tools=(jq git systemctl ssh-keygen flock setsid timeout sed cmp)
# hostname(1) is read only when KNOWLEDGE_HOSTNAME is unset.
[ -n "${KNOWLEDGE_HOSTNAME:-}" ] || tools+=(hostname)
for tool in "${tools[@]}"; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'install: missing required tool: %s\n' "$tool" >&2
    missing=1
  fi
done
if [ "$missing" -ne 0 ]; then
  exit 1
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
checkout="$(cd "$here/.." && pwd)"
# The receipt version is read first, so a broken checkout stops the install before any write.
version="$(tr -d '[:space:]' <"$checkout/VERSION")" || {
  printf 'install: cannot read %s\n' "$checkout/VERSION" >&2
  exit 1
}
if [ -z "$version" ]; then
  printf 'install: %s is empty\n' "$checkout/VERSION" >&2
  exit 1
fi
# The facts live in another repo, never in this checkout.
repo="${KNOWLEDGE_REPO:-}"
if [ -z "$repo" ] && [ -e "$HOME/.agents/common" ]; then
  repo="$(readlink -f "$HOME/.agents/common")"
fi
if [ -z "$repo" ]; then
  printf 'install: no facts repo. Set KNOWLEDGE_REPO to the checkout, or point %s at it.\n' \
    "$HOME/.agents/common" >&2
  exit 2
fi
if ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
  printf 'install: %s is not a git repository. Nothing was written.\n' "$repo" >&2
  exit 2
fi
host="${KNOWLEDGE_HOSTNAME:-$(hostname)}"
config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
state_home="${XDG_STATE_HOME:-$HOME/.local/state}"
bin_dir="$HOME/.local/bin"
unit_dir="$config_home/systemd/user"
key="$HOME/.ssh/id_ed25519_knowledge_$host"
# The SessionStart hook names the repo, so a session syncs the same checkout the timer does. It
# runs detached and bounded: the session never waits on the network, and a hung sync dies after
# 60 s. The timer keeps the facts fresh.
hook_command="KNOWLEDGE_REPO=$(printf '%q' "$repo") setsid -f timeout 60 knowledge-sync >/dev/null 2>&1 || true"

link() { # link TARGET NAME
  ln -sfn "$1" "$bin_dir/$2"
}

mkdir -p "$bin_dir" "$unit_dir"
link "$here/bin/knowledge-sync" knowledge-sync
# knowledge-review arrives with a later task; the link is harmless until then.
link "$here/bin/knowledge-review" knowledge-review
link "$here/bin/knowledge-remember" knowledge-remember
# The Codex plugin starts the MCP server through this absolute path.
link "$checkout/knowledge-mcp/bin/knowledge-mcp" knowledge-mcp

# Units: write to a temp file and replace only on change, so a second run touches nothing.
put() { # put CONTENT_FILE DEST
  if ! cmp -s "$1" "$2"; then install -m 0644 "$1" "$2"; fi
}
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sed "s|@KNOWLEDGE_REPO@|$repo|" "$here/systemd/knowledge-sync.service" >"$tmp/service"
put "$tmp/service" "$unit_dir/knowledge-sync.service"
put "$here/systemd/knowledge-sync.timer" "$unit_dir/knowledge-sync.timer"
systemctl --user daemon-reload
systemctl --user enable --now knowledge-sync.timer

# Agent key: no passphrase, one per host.
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
if [ ! -f "$key" ]; then
  ssh-keygen -q -t ed25519 -N '' -C "knowledge-agent@$host" -f "$key"
fi

# Repo-local identity and ssh command.
git -C "$repo" config --local user.name ntwest
git -C "$repo" config --local user.email 7564298+ntwest@users.noreply.github.com
# knowledge-sync reads the host from here: the timer and the SessionStart hook pass no
# KNOWLEDGE_HOSTNAME, and hostname(1) need not match the key name on the server.
git -C "$repo" config --local knowledge.host "$host"
# Alerts go to the update-rollout store when its checkout is known, so they show once and a click
# starts an agent. Without it they fall back to a notify-send on every run.
if [ -n "${KNOWLEDGE_ROLLOUT_DIR:-}" ]; then
  git -C "$repo" config --local knowledge.rolloutDir "$KNOWLEDGE_ROLLOUT_DIR"
fi
# A detached gc or maintenance run inherits knowledge-sync's lock fd and holds the lock after
# the sync exits, so later syncs would skip silently. Keep both in the foreground.
git -C "$repo" config --local gc.autoDetach false
git -C "$repo" config --local maintenance.autoDetach false
# Fail fast on a dead network: 10 s to connect, and drop a silent link after about 30 s.
git -C "$repo" config --local core.sshCommand \
  "ssh -i $key -o IdentitiesOnly=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=2"

# ~/.agents/common: the one path the shared rules use for the common repo on every machine.
mkdir -p "$HOME/.agents"
if [ -L "$HOME/.agents/common" ] || [ ! -e "$HOME/.agents/common" ]; then
  ln -sfn "$repo" "$HOME/.agents/common"
else
  printf 'install: %s is not a link; left alone, the shared rules expect it to point at %s\n' \
    "$HOME/.agents/common" "$repo" >&2
fi

# SessionStart hooks, one per agent, each added once. An earlier knowledge-sync hook (with or
# without a KNOWLEDGE_REPO) is removed first, so a reinstall or a moved repo leaves exactly one.
# add_session_hook FILE [TIMEOUT]: FILE uses the Claude Code layout, which Codex and Grok share.
# Returns 0 when it changed the file, 1 when it left it alone (unchanged, or not valid JSON; the
# latter is also remembered in skipped_files and fails the install at the end).
skipped_files=()
add_session_hook() {
  local file="$1" timeout="${2-}" out target dir mode staged
  mkdir -p "$(dirname "$file")"
  [ -s "$file" ] || echo '{}' >"$file"
  out="$tmp/$(basename "$file").new"
  if ! jq --arg c "$hook_command" --arg t "$timeout" '
    def ours: (.command // "") | test("(^| )knowledge-sync >/dev/null 2>&1 \\|\\| true$");
    .hooks.SessionStart = (
      [(.hooks.SessionStart // [])[] | .hooks = [(.hooks // [])[] | select(ours | not)] | select(.hooks | length > 0)]
      + [{hooks: [{type: "command", command: $c} + (if $t == "" then {} else {timeout: ($t | tonumber)} end)]}])' \
    "$file" >"$out" 2>/dev/null || [ ! -s "$out" ] || ! jq -e 'type == "object"' "$out" >/dev/null 2>&1; then
    printf 'install: %s is not valid JSON; SessionStart hook not added\n' "$file" >&2
    skipped_files+=("$file")
    return 1
  fi
  # Write only on a real change, so a second run leaves the file (and its formatting) alone.
  if jq -n -e --slurpfile a "$file" --slurpfile b "$out" '$a == $b' >/dev/null; then
    return 1
  fi
  # Through a temp file in the same directory, then a rename; a symlink is written through to its
  # target, so the link stays.
  target="$(readlink -f "$file")"
  dir="$(dirname "$target")"
  mode="$(stat -c %a "$target")"
  staged="$(mktemp "$dir/.knowledge-hook.XXXXXX")"
  if ! { cat "$out" >"$staged" && chmod "$mode" "$staged" && mv -f "$staged" "$target"; }; then
    rm -f "$staged"
    printf 'install: cannot write %s\n' "$file" >&2
    skipped_files+=("$file")
    return 1
  fi
  return 0
}

add_session_hook "$HOME/.claude/settings.json" 10 || true
# Codex and Grok only when installed. Codex runs a new user hook only after it is approved once
# in its /hooks screen; Grok runs ~/.grok/hooks/*.json in any trusted folder.
codex_hook_changed=0
if [ -d "$HOME/.codex" ]; then
  add_session_hook "$HOME/.codex/hooks.json" 60 && codex_hook_changed=1
fi
if [ -d "$HOME/.grok" ]; then
  add_session_hook "$HOME/.grok/hooks/knowledge-sync.json" 60 || true
fi

# Receipt: where this install came from.
receipt="$state_home/installed-components/knowledge-sync"
mkdir -p "$receipt"
printf '%s\n' "$checkout" >"$receipt/source"
git -C "$checkout" rev-parse HEAD >"$receipt/commit" 2>/dev/null || echo unknown >"$receipt/commit"
printf '%s\n' "$version" >"$receipt/version"

printf '\nknowledge-sync installed for host %s.\n' "$host"
if [ "$codex_hook_changed" -eq 1 ]; then
  printf 'Codex: approve the new knowledge-sync SessionStart hook once in Codex with /hooks.\n'
fi
printf 'Commit this public key as knowledge-server/keys/%s.pub in agent-knowledge (the name must equal the hostname).\nIt reaches basement only through a new release and a rerun of docs/rollout.md step 3:\n\n' "$host"
cat "$key.pub"
if [ "${#skipped_files[@]}" -gt 0 ]; then
  printf '\ninstall: the SessionStart hook was not added to these files; fix them and rerun:\n' >&2
  printf '  %s\n' "${skipped_files[@]}" >&2
  exit 1
fi
