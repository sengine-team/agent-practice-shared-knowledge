# shellcheck shell=bash
# Shared harness for the Bash suites. Each suite runs in its own shell.

ok() {
  printf 'ok   - %s\n' "$1"
}

bad() {
  printf 'FAIL - %s\n' "$1"
  failures=$((failures + 1))
}

check() {
  local description="$1"
  shift
  if "$@"; then
    ok "$description"
  else
    bad "$description"
  fi
}

require_no_failures() {
  if ((failures)); then
    printf '%d failure(s)\n' "$failures"
    exit 1
  fi
}

new_test_scratch() {
  scratch="$(mktemp -d)"
  trap 'rm -rf "$scratch"' EXIT
}

isolated_git_home() {
  export HOME="$scratch/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
}

disable_git_maintenance() {
  # Detached Git maintenance can race the next test's cleanup. Git drops these
  # settings on the server side of a local push, so fixtures set receive.autogc there.
  export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=gc.auto GIT_CONFIG_VALUE_0=0 \
    GIT_CONFIG_KEY_1=maintenance.auto GIT_CONFIG_VALUE_1=false
}

# Recreate an empty managed server and a client pointing at it.
reset_managed_fixture() {
  local source_root="$1" server_dir="$2" client_dir="$3" owner_email="$4"
  rm -rf "$server_dir" "$client_dir"
  git init -q --bare -b main "$server_dir"
  git -C "$server_dir" config receive.autogc false
  git -C "$server_dir" config knowledge.ownerEmail "$owner_email"
  mkdir -p "$server_dir/hooks"
  cp "$source_root/knowledge-server/hooks/pre-receive" "$server_dir/hooks/pre-receive"
  cp "$source_root/knowledge-server/hooks/receive-policy.sh" "$server_dir/hooks/receive-policy.sh"
  cp "$source_root"/knowledge-server/lib/*.sh "$server_dir/hooks/"
  chmod +x "$server_dir/hooks/pre-receive"
  git init -q -b main "$client_dir"
  git -C "$client_dir" remote add origin "file://$server_dir"
}

commit_fixture() {
  git -C "$1" add -A && git -C "$1" commit -q -m "$2"
}

# Keep fixture setup and the case under the caller's errexit.
with_fresh_repo() {
  fresh
  "$@"
}

# capture_cli STDERR COMMAND ARG... -> sets code and out, passes stdin through.
capture_cli() {
  local stderr="$1"
  shift
  code=0
  out="$("$@" 2>"$stderr")" || code=$?
}

# count_matches PATTERN [FILE]: grep exits 1 when it counts none, which is an answer here.
count_matches() { grep -c -- "$@" || [ "$?" -eq 1 ]; }

not() {
  ! "$@"
}

real_command() { # NAME -> first NAME on PATH outside version-manager shims, which search PATH again
  local c
  while IFS= read -r c; do
    [[ $c == /* && ${c%/*} != */shims ]] && printf '%s\n' "$c" && return 0
  done < <(type -aP -- "$1")
  printf 'real_command: no %s outside shims\n' "$1" >&2
  return 1
}
