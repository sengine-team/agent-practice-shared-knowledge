# shellcheck shell=bash
# Locate the legacy checkout and inventory local dependencies for a separate cutover.

adopt_select_repo() {
  local settings="$1" link="${KNOWLEDGE_LEGACY_LINK:-$HOME/.agents/common}" source candidate selected
  source="$(jq -r '.sources.facts_repo' <<<"$settings")" || return 2
  if jq -e .config_exists <<<"$settings" >/dev/null; then
    printf '%s\n' "$settings"
    return
  fi
  case "$source" in
    default)
      if [[ ! -e $link && ! -L $link ]]; then
        die "no legacy checkout found at $link. Use --repo to select the existing checkout."
      fi
      [[ -d $link ]] || die "the legacy shared link $link is broken. Use --repo to select the checkout."
      candidate="$(realpath -m -- "$link")" || return 2
      jq --arg repo "$candidate" '.facts_repo = $repo | .sources.facts_repo = "legacy shared link"' <<<"$settings"
      ;;
    KNOWLEDGE_REPO)
      if [[ -e $link || -L $link ]]; then
        candidate="$(realpath -m -- "$link")" || return 2
        selected="$(realpath -m -- "$(jq -r '.facts_repo' <<<"$settings")")" || return 2
        [[ $candidate == "$selected" ]] ||
          die "KNOWLEDGE_REPO and $link select different checkouts. Confirm which one to adopt and use --repo."
      fi
      printf '%s\n' "$settings"
      ;;
    *) printf '%s\n' "$settings" ;;
  esac
}

adopt_select_git_settings() {
  local settings="$1" repo="$2" branch host
  if [[ "$(jq -r .sources.branch <<<"$settings")" == default ]]; then
    branch="$(git -C "$repo" symbolic-ref -q --short HEAD)" || die "$repo has a detached HEAD"
    settings="$(jq --arg branch "$branch" '.branch = $branch | .sources.branch = "Git checkout"' <<<"$settings")" ||
      return 2
  fi
  if [[ "$(jq -r .sources.host <<<"$settings")" == default ]] &&
    host="$(git -C "$repo" config --local --get-all knowledge.host)" && [[ -n $host ]]; then
    [[ $host =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
      die 'ambiguous or invalid Git knowledge.host. Set KNOWLEDGE_HOSTNAME to the intended host or configure host in the selected config.'
    settings="$(jq --arg host "$host" '.host = $host | .sources.host = "Git knowledge.host"' <<<"$settings")" ||
      return 2
  fi
  printf '%s\n' "$settings"
}

# Report local paths without printing command bodies or Git remote URLs.
adopt_report_path() {
  local label="$1" path="$2" target
  [[ -e $path || -L $path ]] || return 0
  target="$(realpath -m -- "$path")"
  if [[ $target == "$path" ]]; then
    printf '  %s: %s\n' "$label" "$path"
  else
    printf '  %s: %s -> %s\n' "$label" "$path" "$target"
  fi
  if [[ ! -e $path ]]; then printf '    Target is missing.\n'; fi
}

adopt_report_service() {
  local file="$1" service="$2" repo="$3" line target launcher
  while IFS= read -r line || [[ -n $line ]]; do
    case "$line" in
      'Environment=KNOWLEDGE_REPO='* | 'Environment="KNOWLEDGE_REPO='*)
        target="${line#*KNOWLEDGE_REPO=}"
        target="${target%\"}"
        if [[ $target == /* && $target != *://* && $target != *'='* ]]; then
          target="$(realpath -m -- "$target")"
          printf '    Facts path in unit: %s\n' "$target"
          if [[ $target != "$repo" ]]; then printf '    Unit selects another checkout.\n'; fi
        else
          printf '    Verify the facts path in this unit before cutover.\n'
        fi
        ;;
      ExecStart=*)
        # Recognize the legacy launcher form and unadorned absolute command paths.
        launcher="${line#ExecStart=}"
        launcher="${launcher//%h/$HOME}"
        launcher="${launcher#\"}"
        launcher="${launcher%\"}"
        if [[ $launcher == /*/"$service" && -e $launcher ]]; then
          adopt_report_path 'Unit launcher' "$launcher"
        else
          printf '    Verify the ExecStart target before cutover.\n'
        fi
        ;;
    esac
  done <"$file"
}

adopt_report_units() (
  local dir="$1" service="$2" repo="$3" unit file link
  [[ -d $dir ]] || return 0
  shopt -s nullglob
  for unit in "$service.service" "$service.timer"; do
    file="$dir/$unit"
    adopt_report_path 'User unit' "$file"
    if [[ -f $file && $unit == *.service ]]; then
      adopt_report_service "$file" "$service" "$repo"
    fi
    for link in "$dir"/*.wants/"$unit" "$dir"/*.requires/"$unit"; do
      if [[ -L $link ]]; then adopt_report_path 'Unit enabled by' "$link"; fi
    done
  done
)

adopt_report_receipt() {
  local release="$1" source version commit
  local receipt="${XDG_STATE_HOME:-$HOME/.local/state}/installed-components/knowledge-sync"
  adopt_report_path 'Install receipt' "$receipt"
  if [[ -f "$receipt/version" ]]; then
    version="$(<"$receipt/version")"
    if [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]]; then
      printf '  Previous release version: %s\n' "$version"
    fi
  fi
  if [[ -f "$receipt/commit" ]]; then
    commit="$(<"$receipt/commit")"
    if [[ $commit =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
      printf '  Previous release commit: %s\n' "$commit"
    fi
  fi
  if [[ -f "$receipt/source" ]]; then
    source="$(<"$receipt/source")"
    if [[ $source == /* && $source != *$'\n'* ]]; then
      adopt_report_path 'Previous release source' "$source"
      if [[ "$(realpath -m -- "$source")" != "$release" ]]; then
        printf '    The previous release came from another checkout or unpacked release.\n'
      fi
    fi
  fi
}

adopt_report() {
  local settings="$1" repo="$2" release="$3" role file name remote
  local link="${KNOWLEDGE_LEGACY_LINK:-$HOME/.agents/common}"
  local user_config="${XDG_CONFIG_HOME:-$HOME/.config}"

  printf 'Settings to use after adoption\n'
  local_report_settings "$settings" "$repo"
  for role in AUTHOR COMMITTER; do
    if local_git_identity "$repo" "$role"; then
      printf 'Git %s: ready\n' "${role,,}"
    else
      printf 'Git %s: missing identity. Configure checkout user.name and user.email before adoption.\n' "${role,,}"
    fi
  done
  printf '\nLegacy installation\n'
  adopt_report_path 'Shared checkout' "$link"
  if [[ -e "$link" && "$(realpath -m -- "$link")" != "$repo" ]]; then
    printf '    The shared path points to another checkout. Existing consumers will still use it.\n'
  fi
  adopt_report_receipt "$release"
  for name in agent-knowledge knowledge-remember knowledge-sync knowledge-review knowledge-mcp knowledge-owner-ssh knowledge-auto-approve knowledge-nightly-review; do
    adopt_report_path 'Launcher' "$HOME/.local/bin/$name"
  done
  for file in .claude/settings.json .claude/plugins/installed_plugins.json .codex/config.toml \
    .codex/hooks.json .grok/config.toml .grok/hooks; do
    adopt_report_path 'Agent settings' "$HOME/$file"
  done
  for name in knowledge-sync knowledge-auto-approve knowledge-nightly-review knowledge-semantic; do
    adopt_report_units "$user_config/systemd/user" "$name" "$repo"
    adopt_report_units "${XDG_DATA_HOME:-$HOME/.local/share}/systemd/user" "$name" "$repo"
    if [[ $user_config != "$HOME/.config" ]]; then
      adopt_report_units "$HOME/.config/systemd/user" "$name" "$repo"
    fi
  done
  if git -C "$repo" config --local --get core.sshCommand >/dev/null 2>&1; then
    printf '  Checkout Git has a local SSH command.\n'
  fi
  while IFS= read -r remote; do
    [[ -z $remote ]] || printf '  Git remote: %s\n' "$remote"
  done < <(git -C "$repo" remote)
  if [[ "$(jq -r '.sources["semantic.url"]' <<<"$settings")" == KNOWLEDGE_SEMANTIC_URL ]]; then
    printf '  The semantic endpoint comes from the environment for this invocation.\n'
  elif ! jq -e '.semantic.enabled' <<<"$settings" >/dev/null; then
    printf '  Adoption leaves semantic requests disabled. An implicit endpoint from an older launcher is omitted.\n'
  fi
  if [[ "$(jq -r '.sync.mode' <<<"$settings")" == off ]]; then
    printf '  Adoption leaves sync off in the new CLI. Legacy hooks and timers can still invoke the old launcher.\n'
  fi
  printf '\nBefore launcher cutover, save the listed links, receipts, Git settings, plugin registrations and hooks.\n'
  printf 'Record enabled and running unit states and verify service targets, especially auto-approval and nightly review.\n'
  printf 'Keep the prior binaries and credentials. For rollback, stop new jobs, restore the saved settings, and verify the old launcher reads the same checkout.\n'
  printf 'Applying adoption changes only the config.\n'
}
