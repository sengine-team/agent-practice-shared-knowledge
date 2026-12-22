# shellcheck shell=bash
# Stop a command dead at a chosen Git call. Source after tests/test-lib.bash.

# git_killing WHEN WORD DIR: put a git in DIR that kills the process group in $KILL_GROUP
# before or after one real git call that has the argument WORD, as a lost machine or a stopped unit would.
git_killing() {
  local real
  real="$(real_command git)" || return 1
  mkdir -p "$3"
  cat >"$3/git" <<FAKE
#!/usr/bin/env bash
stop() { kill -9 -- "-\$(<"\$KILL_GROUP")"; }
hit=0
for word; do [[ \$word != $2 ]] || hit=1; done
[[ \$hit == 0 || $1 != before ]] || { stop; exit 1; }
code=0
"$real" "\$@" || code=\$?
[[ \$hit == 0 || $1 != after ]] || stop
exit "\$code"
FAKE
  chmod +x "$3/git"
}

# run_killed DIR COMMAND...: run COMMAND in its own process group with DIR's git first on PATH.
run_killed() {
  local dir="$1"
  shift
  export KILL_GROUP="$dir/group"
  # shellcheck disable=SC2016
  PATH="$dir:$PATH" setsid --wait bash -c 'echo "$$" >"$KILL_GROUP"; exec "$@"' _ "$@" >"$dir/out" 2>&1
}
