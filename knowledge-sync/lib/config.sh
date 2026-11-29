# shellcheck shell=bash
# Resolve config without changing the caller's directory, options, or environment.
ak_config_path() {
  local path=${1:-${KNOWLEDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-knowledge/config.json}}
  case "$path" in
    /*) printf '%s\n' "$path" ;;
    *) printf '%s/%s\n' "$PWD" "$path" ;;
  esac
}

ak_config_resolve() (
  local path allow_missing=false explicit=false exists=false file=/dev/null
  local library resolved branch remote option
  local -a overrides=()
  while (($#)); do
    option=$1
    shift
    case "$option" in
      --allow-missing)
        allow_missing=true
        continue
        ;;
      --config | --repo | --sync | --remote | --branch) ;;
      *)
        printf 'config: unknown option %s\n' "$option" >&2
        return 2
        ;;
    esac
    if [[ -z ${1-} ]]; then
      printf 'config: %s needs a value\n' "$option" >&2
      return 2
    fi
    if [[ $option == --config ]]; then
      path=$1
      explicit=true
    else
      overrides+=(--arg "${option#--}" "$1")
    fi
    shift
  done

  path=$(ak_config_path "${path:-}") || return 2
  if [[ -e $path || -L $path ]]; then
    if [[ ! -f $path || ! -r $path ]]; then
      printf 'config: expected a readable regular file at %s\n' "$path" >&2
      return 2
    fi
    file=$path
    exists=true
  elif [[ $allow_missing == false && ($explicit == true || -n ${KNOWLEDGE_CONFIG:-}) ]]; then
    printf 'config: selected file %s is missing; check its path or run setup\n' "$path" >&2
    return 2
  fi
  command -v jq >/dev/null || {
    printf 'config: install jq to read settings\n' >&2
    return 2
  }
  library=${BASH_SOURCE[0]%/*}
  local machine=${KNOWLEDGE_HOSTNAME:-}
  if [[ -z $machine ]]; then
    machine=$(uname -n) || return 2
  fi
  resolved=$(jq -ne --slurpfile settings "$file" --arg path "$path" --argjson exists "$exists" \
    --arg cwd "$PWD" --arg hostDefault "$machine" \
    --arg dataRoot "${XDG_DATA_HOME:-$HOME/.local/share}" \
    "${overrides[@]}" -f "$library/config.jq") || {
    printf 'config: check settings at %s\n' "$path" >&2
    return 2
  }
  branch=$(jq -r .branch <<<"$resolved") || return 2
  remote=$(jq -r .sync.remote <<<"$resolved") || return 2
  if ! git check-ref-format "refs/heads/$branch" || ! git check-ref-format "refs/remotes/$remote/probe"; then
    printf 'config: invalid Git branch or remote name at %s\n' "$path" >&2
    return 2
  fi
  printf '%s\n' "$resolved"
)
