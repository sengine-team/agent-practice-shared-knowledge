# shellcheck shell=bash
# Resolve config without changing the caller's directory, options, or environment.
ak_config_path() {
  local path=${1:-${KNOWLEDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-knowledge/config.json}}
  case "$path" in
    /*) printf '%s\n' "$path" ;;
    *) printf '%s/%s\n' "$PWD" "$path" ;;
  esac
}

ak_config_error() {
  printf 'config: %s\n' "$*" >&2
  return 2
}

ak_config_validate_git() {
  local branch remote
  branch="$(jq -r .branch <<<"$1")" || return 2
  remote="$(jq -r .sync.remote <<<"$1")" || return 2
  if ! git check-ref-format "refs/heads/$branch" || ! git check-ref-format "refs/remotes/$remote/probe"; then
    ak_config_error "invalid Git branch or remote name at $2"
  fi
}

ak_config_data_file() {
  local path="$1" required="$2"
  if [[ -e $path || -L $path ]]; then
    if [[ -f $path && -r $path ]]; then
      printf '%s\n' "$path"
    else
      ak_config_error "expected a readable regular file at $path"
    fi
  elif [[ $required == true ]]; then
    ak_config_error "selected file $path is missing; check its path or run setup"
  else
    printf '%s\n' /dev/null
  fi
}

ak_config_read() {
  local path="$1" required="$2" snapshot="$3"
  shift 3
  local exists=false file=/dev/null library="${BASH_SOURCE[0]%/*}" target resolved
  file="$(ak_config_data_file "$path" "$required")" || return 2
  if [[ $file != /dev/null ]]; then exists=true; fi
  if [[ $snapshot == true ]]; then
    target="$(realpath -m -- "$path")" || return 2
    if [[ $exists == true ]]; then file=$target; fi
  fi
  command -v jq >/dev/null || {
    ak_config_error 'install jq to read settings'
    return 2
  }
  local machine=${KNOWLEDGE_HOSTNAME:-}
  if [[ -z $machine ]]; then machine="$(uname -n)" || return 2; fi
  resolved="$(jq -ne --slurpfile settings "$file" --arg path "$path" --argjson exists "$exists" \
    --arg target "${target:-}" --arg cwd "$PWD" --arg hostDefault "$machine" \
    --arg dataRoot "${XDG_DATA_HOME:-$HOME/.local/share}" "$@" -f "$library/config.jq")" ||
    {
      ak_config_error "check settings at $path"
      return 2
    }
  ak_config_validate_git "$resolved" "$path" || return 2
  printf '%s\n' "$resolved"
}

ak_config_resolve() {
  local path='' allow_missing=false snapshot=false required=false option
  local -a overrides=()
  while (($#)); do
    option="$1"
    shift
    case "$option" in
      --allow-missing)
        allow_missing=true
        continue
        ;;
      --snapshot)
        snapshot=true
        continue
        ;;
      --config | --repo | --sync | --remote | --branch | --transport) ;;
      *)
        ak_config_error "unknown option $option"
        return 2
        ;;
    esac
    [[ -n ${1-} ]] || {
      ak_config_error "$option needs a value"
      return 2
    }
    if [[ $option == --config ]]; then
      path="$1"
    else
      overrides+=(--arg "${option#--}" "$1")
    fi
    shift
  done
  if [[ $allow_missing == false && -n $path${KNOWLEDGE_CONFIG:-} ]]; then required=true; fi
  path="$(ak_config_path "$path")" || return 2
  ak_config_read "$path" "$required" "$snapshot" "${overrides[@]}"
}

# Compare with the document read by the resolver, then publish under the directory lock.
ak_config_publish() (
  local path="$1" target="$2" old="$3" output="$4" dir="${2%/*}/" staged_config
  umask 077
  mkdir -p -- "$dir"
  exec {config_lock}<"$dir"
  flock -x "$config_lock"
  [[ "$(realpath -m -- "$path")" == "$target" ]] || die 'the config path changed while setting up. Retry.'
  if [[ $old != null ]]; then
    if [[ ! -f $target ]] || ! jq -en --slurpfile current "$target" --argjson old "$old" '$current == [$old]' >/dev/null; then
      die 'the config changed while setting up. Retry.'
    fi
    if jq -en --argjson old "$old" --argjson new "$output" '$old == $new' >/dev/null; then return 0; fi
  fi

  staged_config="$(mktemp "$dir/.agent-knowledge-config.XXXXXX")"
  trap 'rm -f -- "$staged_config"' EXIT
  printf '%s\n' "$output" >"$staged_config"
  if [[ $old == null ]]; then
    ln -T -- "$staged_config" "$target" || die 'the config appeared while setting up. Retry.'
  else
    mv -fT -- "$staged_config" "$target"
  fi
)
