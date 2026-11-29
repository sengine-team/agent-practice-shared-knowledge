# shellcheck shell=bash
# Locate the legacy checkout and inventory local dependencies for a separate cutover.

adopt_select_repo() {
  local link="$HOME/.agents/common" source candidate selected
  source="$(jq -r '.sources.facts_repo' <<<"$settings")"
  if [[ -e $link || -L $link ]]; then
    candidate="$(realpath -m -- "$link")"
    if [[ $source == default && $has_config == false ]]; then
      [[ -d $link ]] || die "the legacy shared link $link is broken. Use --repo to select the checkout."
      settings="$(ak_config_resolve "${options[@]}" --repo "$candidate")" || exit 2
      legacy_selected=true
    elif [[ $source == KNOWLEDGE_REPO && $has_config == false ]]; then
      selected="$(realpath -m -- "$(jq -r '.facts_repo' <<<"$settings")")"
      if [[ $candidate != "$selected" ]]; then
        die "KNOWLEDGE_REPO and $link select different checkouts. Confirm which one to adopt and use --repo."
      fi
    fi
  elif [[ $source == default && $has_config == false ]]; then
    die "no legacy checkout found at $link. Use --repo to select the existing checkout."
  fi
}

adopt_select_git_settings() {
  local host_source
  if [[ $branch_source == default ]]; then
    branch="$(git -C "$repo" symbolic-ref -q --short HEAD)" || die "$repo has a detached HEAD"
    settings="$(jq --arg branch "$branch" '.branch = $branch | .sources.branch = "Git checkout"' <<<"$settings")"
  fi
  host_source="$(jq -r '.sources.host' <<<"$settings")"
  if [[ $host_source == default ]]; then
    legacy_host="$(git -C "$repo" config --local --get-all knowledge.host)" || legacy_host=
    if [[ -n $legacy_host ]]; then
      [[ $legacy_host =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
        die 'ambiguous or invalid Git knowledge.host. Set KNOWLEDGE_HOSTNAME to the intended host or configure host in the selected config.'
      settings="$(jq --arg host "$legacy_host" '.host = $host | .sources.host = "Git knowledge.host"' <<<"$settings")"
    fi
  fi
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

adopt_report_units() (
  local dir="$1" service="$2" unit file link line target launcher
  [[ -d $dir ]] || return 0
  shopt -s nullglob
  for unit in "$service.service" "$service.timer"; do
    file="$dir/$unit"
    adopt_report_path 'User unit' "$file"
    if [[ -f $file && $unit == *.service ]]; then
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
    fi
    for link in "$dir"/*.wants/"$unit" "$dir"/*.requires/"$unit"; do
      if [[ -L $link ]]; then adopt_report_path 'Unit enabled by' "$link"; fi
    done
  done
)

adopt_report() {
  local role file name source remote version commit
  local user_config="${XDG_CONFIG_HOME:-$HOME/.config}"
  local receipt="${XDG_STATE_HOME:-$HOME/.local/state}/installed-components/knowledge-sync"

  printf 'Settings to use after adoption\n'
  if [[ -n $transport_flag ]]; then
    settings="$(jq --arg transport "$transport_flag" '.sync.transport = $transport | .sources["sync.transport"] = "--transport"' <<<"$settings")"
  fi
  report_settings
  for role in AUTHOR COMMITTER; do
    if ident_ready "$role"; then
      printf 'Git %s: ready\n' "${role,,}"
    else
      printf 'Git %s: missing identity. Configure checkout user.name and user.email before adoption.\n' "${role,,}"
    fi
  done
  printf '\nLegacy installation\n'
  adopt_report_path 'Shared checkout' "$HOME/.agents/common"
  if [[ -e "$HOME/.agents/common" && "$(realpath -m -- "$HOME/.agents/common")" != "$repo" ]]; then
    printf '    The shared path points to another checkout. Existing consumers will still use it.\n'
  fi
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
  for name in agent-knowledge knowledge-remember knowledge-sync knowledge-review knowledge-mcp knowledge-owner-ssh knowledge-auto-approve knowledge-nightly-review; do
    adopt_report_path 'Launcher' "$HOME/.local/bin/$name"
  done
  for file in .claude/settings.json .claude/plugins/installed_plugins.json .codex/config.toml \
    .codex/hooks.json .grok/config.toml .grok/hooks; do
    adopt_report_path 'Agent settings' "$HOME/$file"
  done
  for name in knowledge-sync knowledge-auto-approve knowledge-nightly-review knowledge-semantic; do
    adopt_report_units "$user_config/systemd/user" "$name"
    adopt_report_units "${XDG_DATA_HOME:-$HOME/.local/share}/systemd/user" "$name"
    if [[ $user_config != "$HOME/.config" ]]; then
      adopt_report_units "$HOME/.config/systemd/user" "$name"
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
