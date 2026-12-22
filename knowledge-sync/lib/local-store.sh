# shellcheck shell=bash
# Initialize and diagnose the local facts checkout. Only setup publishes its config.

local_store_has_facts() {
  [[ -d "$1/knowledge/facts" && ! -L "$1/knowledge" && ! -L "$1/knowledge/facts" ]] &&
    git -C "$1" rev-parse --verify -q HEAD >/dev/null
}

local_store_missing() {
  local source
  source="$(jq -r .sources.facts_repo <<<"$2")"
  die "$1 (selected by $source) is missing or is not the root of an initialized facts checkout. Check --repo or run setup."
}

local_git_identity() {
  git -C "$1" -c user.useConfigOnly=true var "GIT_${2}_IDENT" >/dev/null 2>&1
}

local_init_checkout() (
  local repo="$1" branch="$2" parent="${1%/*}/" ancestor="${1%/*}" contents stage
  while [[ -n $ancestor && ! -d $ancestor ]]; do ancestor="${ancestor%/*}"; done
  if git -C "${ancestor:-/}" rev-parse --git-dir >/dev/null 2>&1; then
    die "the destination is inside an existing Git checkout: $repo"
  fi
  if [[ -e $repo ]]; then
    contents="$(ls -A -- "$repo")" || die "cannot inspect the destination: $repo"
    [[ -d $repo && -z $contents ]] || die "the destination is not an empty directory: $repo"
  fi
  mkdir -p -- "$parent"
  stage="$(mktemp -d "${parent}.agent-knowledge-store.XXXXXX")"
  trap 'rm -rf -- "$stage"' EXIT
  git -C "$stage" init -q --template= -b "$branch"
  touch -- "$stage/.git/agent-knowledge-setup"
  mv -T -- "$stage" "$repo" || die "cannot initialize checkout at $repo"
)

local_ensure_identity() {
  local repo="$1" adopt="$2" name email
  if local_git_identity "$repo" AUTHOR && local_git_identity "$repo" COMMITTER; then return 0; fi
  if [[ $adopt == false && -t 0 ]]; then
    printf 'Configure user.name and user.email in %s only.\n' "$repo" >&2
    read -r -p 'Git name (empty to cancel): ' name || die 'setup cancelled'
    [[ -n $name ]] || die 'setup cancelled'
    read -r -p 'Git email (empty to cancel): ' email || die 'setup cancelled'
    [[ $email =~ ^[^[:space:]\<\>@]+@[^[:space:]\<\>@]+$ ]] || die 'enter a valid email address'
    git -C "$repo" config --local user.name "$name"
    git -C "$repo" config --local user.email "$email"
    if local_git_identity "$repo" AUTHOR && local_git_identity "$repo" COMMITTER; then return 0; fi
  fi
  die "Git author or committer identity is missing for $repo. Configure user.name and user.email in that checkout, then rerun setup."
}

local_commit_initial_facts() (
  local repo="$1" marker='knowledge/facts/.gitkeep' changes
  cd -- "$repo"
  exec {store_lock}>>.git/knowledge.lock
  flock -x "$store_lock"
  if git rev-parse --verify -q HEAD >/dev/null; then return 0; fi

  changes="$(git status --porcelain --untracked-files=all -- . ":(exclude)$marker")"
  [[ -z $changes ]] || die 'the pending checkout has unrelated files or staging. Move them aside before retrying.'
  [[ ! -L knowledge && ! -L knowledge/facts && ! -L $marker ]] ||
    die 'the pending checkout contains a symlink in the facts path'
  if [[ -e $marker ]]; then
    [[ -f $marker && ! -s $marker ]] || die 'the pending checkout has a modified facts marker'
  fi
  mkdir -p -- "${marker%/*}"
  touch -- "$marker"
  git add -- "$marker"
  git -c user.useConfigOnly=true commit -q -m 'Initialize facts checkout' --only -- "$marker" ||
    die 'could not initialize the facts commit. Retry setup.'
)

local_setup_locations() {
  local repo="$1" release="$2" target="$3"
  case "$repo/" in "$release/"*) die 'the facts checkout must be outside the release directory' ;; esac
  case "$release/" in "$repo/"*) die 'the release directory must be outside the facts checkout' ;; esac
  case "$target/" in
    "$repo/"* | "$release/"*) die 'the config must be outside both the facts checkout and the release directory' ;;
  esac
}

local_setup_document() {
  jq --arg repo "$2" --arg stored "$3" --argjson adopt "$4" '
    . as $s
    | (.document // {version:1,sync:{mode:"off"},semantic:{enabled:false}})
    | if $stored != $repo or $adopt then .facts_repo = $repo else . end
    | if $s.sources.branch == "--branch" or ($adopt and .branch == null) then .branch = $s.branch else . end
    | if $s.sources.host == "Git knowledge.host" then .host = $s.host else . end
    | if $s.sources["sync.mode"] == "--sync" then .sync.mode = $s.sync.mode else . end
    | if $s.sources["sync.remote"] == "--remote" then .sync.remote = $s.sync.remote else . end
    | if $s.sources["sync.transport"] == "--transport" then .sync.transport = $s.sync.transport else . end
  ' <<<"$1"
}

local_setup_previous_repo() {
  local stored="$1" repo="$2" source="$3"
  if [[ -z $stored ]]; then return 0; fi
  stored="$(realpath -m -- "$stored")" || return 2
  if [[ $repo != "$stored" && $source != --repo ]]; then
    die 'KNOWLEDGE_REPO selects a different checkout from the config. Use --repo to confirm the change.'
  fi
  printf '%s\n' "$stored"
}

local_prepare_adoption() {
  local settings="$1" repo="$2"
  if ! ak_git_checkout_root "$repo" || ! local_store_has_facts "$repo"; then
    local_store_missing "$repo" "$settings"
  fi
  adopt_select_git_settings "$settings" "$repo"
}

local_setup() {
  local settings="$1" release="$2" adopt="$3" dry_run="$4"
  local repo config target source stored branch current before output
  umask 077
  if [[ $adopt == true ]]; then settings="$(adopt_select_repo "$settings")" || exit 2; fi
  repo="$(realpath -m -- "$(jq -r .facts_repo <<<"$settings")")"
  config="$(jq -r .config_path <<<"$settings")"
  target="$(jq -r .config_target <<<"$settings")"
  source="$(jq -r .sources.facts_repo <<<"$settings")"
  stored="$(jq -r '.stored_facts_repo // empty' <<<"$settings")"
  local_setup_locations "$repo" "$release" "$target"
  stored="$(local_setup_previous_repo "$stored" "$repo" "$source")" || exit 2

  if [[ $adopt == true ]]; then
    settings="$(local_prepare_adoption "$settings" "$repo")" || exit 2
  fi
  branch="$(jq -r .branch <<<"$settings")"
  if [[ $adopt == false ]]; then local_setup_checkout "$settings" "$repo" "$branch" "$stored"; fi
  current="$(git -C "$repo" symbolic-ref -q --short HEAD)" || die "$repo has a detached HEAD"
  [[ $current == "$branch" ]] || die "$repo is on $current. Select its branch with --branch or check out $branch."
  if [[ $dry_run == true ]]; then
    adopt_report "$settings" "$repo" "$release"
    return
  fi
  # Run outside a conditional so any failed Git configuration write aborts setup.
  local_ensure_identity "$repo" "$adopt"
  if [[ $adopt == false && -f "$repo/.git/agent-knowledge-setup" ]]; then local_commit_initial_facts "$repo"; fi
  local_store_has_facts "$repo" || local_store_missing "$repo" "$settings"

  before="$(jq -c .document <<<"$settings")"
  output="$(local_setup_document "$settings" "$repo" "$stored" "$adopt")"
  ak_config_publish "$config" "$target" "$before" "$output"
  printf 'Facts checkout: %s\nConfig: %s\n' "$repo" "$config"
}

local_setup_checkout() {
  local settings="$1" repo="$2" branch="$3" stored="$4"
  if ak_git_checkout_root "$repo"; then
    if [[ ! -f "$repo/.git/agent-knowledge-setup" && $repo != "$stored" ]]; then
      die "a Git checkout already exists at $repo. Use setup --adopt --dry-run to inspect it."
    fi
  else
    if [[ $repo == "$stored" && "$(jq -r .sources.facts_repo <<<"$settings")" != --repo ]]; then
      local_store_missing "$repo" "$settings"
    fi
    local_init_checkout "$repo" "$branch"
  fi
}
