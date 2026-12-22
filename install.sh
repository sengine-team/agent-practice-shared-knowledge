#!/usr/bin/env bash
# Accept "sh install.sh" from suite installers.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail

die() {
  printf 'install: %s\n' "$*" >&2
  exit 1
}
usage_error() {
  printf 'install: %s (see --help)\n' "$*" >&2
  exit 2
}
usage() {
  cat <<'HELP'
Usage: ./install.sh [--host auto|all|claude|codex|grok|agy|none|<csv>]
                    [--skip-cli] [--dry-run] [--uninstall] [--setup]
Auto selects installed hosts. Repeat --host or use a comma-separated list.
--cli-only and --user select --host none. --skip-cli leaves CLI links alone.
On a machine with the approver key, the CLI install also copies and starts the auto-approve
and nightly review timers. --skip-cli leaves them alone too.
--setup initializes the local facts checkout. Uninstall preserves facts and settings.
HELP
}

hosts=(claude codex grok agy)
selected=() requests=()
action=install dry=false cli=true setup=false
while (($#)); do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --host)
      (($# >= 2)) || usage_error '--host needs a value'
      requests+=("$2")
      shift
      ;;
    --cli-only | --user) requests+=(none) ;;
    --dry-run) dry=true ;;
    --uninstall) action=uninstall ;;
    --skip-cli) cli=false ;;
    --setup) setup=true ;;
    *) usage_error "unknown argument: $1" ;;
  esac
  shift
done
[[ $setup == false || $action == install ]] || usage_error '--setup conflicts with --uninstall'
(("${#requests[@]}")) || requests=(auto)
for list in "${requests[@]}"; do
  case "$list" in
    auto | all | none)
      (("${#requests[@]}" == 1)) || usage_error "use $list alone"
      if [[ $list == all ]]; then selected=("${hosts[@]}"); fi
      if [[ $list == auto ]]; then
        for host in "${hosts[@]}"; do
          if command -v "$host" >/dev/null; then selected+=("$host"); else printf 'Skipping missing %s\n' "$host"; fi
        done
      fi
      ;;
    *)
      [[ -n $list && $list != ,* && $list != *, && $list != *,,* ]] || usage_error "invalid host list: $list"
      IFS=, read -ra names <<<"$list"
      for host in "${names[@]}"; do
        case "$host" in claude | codex | grok | agy) ;; *) usage_error "unknown host: $host" ;; esac
        [[ " ${selected[*]} " == *" $host "* ]] || selected+=("$host")
      done
      ;;
  esac
done
for tool in git jq flock "${selected[@]}"; do
  command -v "$tool" >/dev/null || die "missing required tool: $tool"
done
release="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
if [[ $dry == true ]]; then
  prefix="${XDG_DATA_HOME:-$HOME/.local/share}/agent-practices/agent-practice-shared-knowledge"
  printf '%s runtime %q\n' "$action" "$prefix"
  if [[ $cli == true ]]; then
    for name in agent-knowledge knowledge-remember knowledge-sync knowledge-review knowledge-auto-approve knowledge-nightly-review; do
      printf '%s launcher %q\n' "$action" "$HOME/.local/bin/$name"
    done
    if [[ -f $HOME/.ssh/id_ed25519_knowledge_approver ]]; then printf '%s auto-approve and nightly review timers\n' "$action"; fi
  fi
  for host in "${selected[@]}"; do printf 'install-hosts.sh %q %q (plugin and MCP registration)\n' "$action" "$host"; done
  if [[ $setup == true ]]; then printf 'agent-knowledge setup\n'; fi
  exit 0
fi
exec "$release/scripts/install-runtime.sh" "$action" "$cli" "$setup" "${selected[@]}"
