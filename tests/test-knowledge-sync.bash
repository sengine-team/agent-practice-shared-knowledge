#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SYNC="$ROOT/knowledge-sync/bin/knowledge-sync"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
OWNER_EMAIL='sync@example.test'
export GIT_AUTHOR_NAME='Synthetic Sync' GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME='Synthetic Sync' GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_ROLE=agent KNOWLEDGE_HOST=testhost KNOWLEDGE_HOSTNAME=testhost
unset KNOWLEDGE_ALERT_COMMAND KNOWLEDGE_REPO KNOWLEDGE_CONFIG XDG_CONFIG_HOME
managed_config="$scratch/managed.json"
hosted_config="$scratch/hosted.json"
printf '%s\n' '{"version":1,"host":"testhost","sync":{"mode":"manual","transport":"managed"}}' >"$managed_config"
printf '%s\n' '{"version":1}' >"$hosted_config"

server="$scratch/server.git"
A="$scratch/A"
B="$scratch/B"
stubs="$scratch/stubs"
calls="$scratch/calls"
code=0
ORIG_PATH="$PATH"

fact() { # fact BODY_LINES [TAG]
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-10-29\n---\n'
  local i
  for ((i = 1; i <= $1; i++)); do printf 'line %d %s\n' "$i" "${2:-}"; done
}

fresh() {
  rm -rf "$B" "$stubs" "$calls"
  mkdir -p "$stubs"
  PATH="$stubs:$ORIG_PATH"
  stub notify-send
  reset_managed_fixture "$ROOT" "$server" "$A" "$OWNER_EMAIL"
  mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/cases" "$A/agents/machines"
  fact 3 >"$A/knowledge/facts/a.md"
  echo seed >"$A/knowledge/inbox/i.md"
  echo seed >"$A/agents/AGENTS.md"
  echo seed >"$A/agents/machines/testhost.md"
  commit_fixture "$A" seed
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  git clone -q "file://$server" "$B"
  git -C "$B" config user.name 'Synthetic Sync'
  git -C "$B" config user.email "$OWNER_EMAIL"
  git -C "$B" config knowledge.regenerateInstructions true
  git -C "$A" branch -q --set-upstream-to=origin/main main
}

stub() { # stub NAME  (body on stdin) -> records "NAME args" in $calls
  {
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nprintf "%s %%s|%%s|%%s\\n" "$1" "${2-}" "${KNOWLEDGE_UNATTENDED-}" >>"%s"\nexit 0\n' "$1" "$calls"
  } >"$stubs/$1"
  chmod +x "$stubs/$1"
}

sync() { # sync DIR
  code=0
  "$SYNC" --config "$managed_config" --repo "$1" >"$scratch/sync.out" 2>&1 || code=$?
}
server_main() { git -C "$server" rev-parse refs/heads/main; }
# Capture the log first: under pipefail, `git log | grep -q` fails whenever grep exits on the
# first match before git log has written everything (git log dies of SIGPIPE, status 141).
server_has_msg() { local log; log="$(git -C "$server" log main --format=%s)" && grep -qxF -- "$1" <<<"$log"; }
conflict_ref() { git -C "$server" for-each-ref --format='%(refname)' "refs/heads/conflict/testhost/*"; }
conflict_has_msg() {
  local r log
  r="$(conflict_ref | head -1)"
  [ -n "$r" ] && log="$(git -C "$server" log "$r" --format=%s)" && grep -qxF -- "$1" <<<"$log"
}
alerted() { grep -q '^notify-send ' "$calls" 2>/dev/null; }

push_local_fact() {
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  sync "$B"
  check "${FUNCNAME[0]}" server_has_msg "fact b"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
}
pull_remote_fact() {
  fact 2 x >"$A/knowledge/facts/b.md"; commit_fixture "$A" "fact b"
  git -C "$A" push -q origin main >/dev/null 2>&1
  sync "$B"
  check "${FUNCNAME[0]}" test -f "$B/knowledge/facts/b.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
}
non_ff_retries_after_rebase() {
  fact 2 x >"$A/knowledge/facts/a2.md"; commit_fixture "$A" "fact a2"
  git -C "$A" push -q origin main >/dev/null 2>&1
  fact 2 y >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  # B has not fetched: it must rebase onto A's commit and push.
  GIT_COMMITTER_EMAIL=wrong@example.test sync "$B"
  check "${FUNCNAME[0]} both on main" bash -c "git -C '$server' log main --format=%s | grep -qx 'fact a2' && git -C '$server' log main --format=%s | grep -qx 'fact b'"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
}
rebase_conflict_moves_commits_to_conflict_branch() {
  echo A >>"$A/knowledge/inbox/i.md"; commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"; commit_fixture "$B" "inbox B"
  sync "$B"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} commit on conflict branch" conflict_has_msg "inbox B"
  check "${FUNCNAME[0]} B main equals server main" test "$(git -C "$B" rev-parse HEAD)" = "$(server_main)"
  check "${FUNCNAME[0]} alert recorded" alerted
  check "${FUNCNAME[0]} B clean" test -z "$(git -C "$B" status --porcelain)"
}

managed_recovery_keeps_head_changed_during_backup() {
  printf 'local rule\n' >"$B/agents/AGENTS.md"
  commit_fixture "$B" "local rules"
  local original
  original="$(git -C "$B" rev-parse HEAD)"
  cat >"$B/.git/hooks/pre-push" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
while read -r _ _ remote_ref _; do
  if [[ $remote_ref == refs/heads/conflict/* ]]; then
    git commit -q --allow-empty -m 'commit during recovery backup'
  fi
done
HOOK
  chmod +x "$B/.git/hooks/pre-push"
  sync "$B"
  check "managed recovery reports changed checkout" test "$code" -eq 2
  check "managed recovery keeps the current HEAD" test "$(git -C "$B" log -1 --format=%s)" = 'commit during recovery backup'
  check "managed recovery saves only the original head" test "$(git -C "$server" rev-parse "$(conflict_ref)")" = "$original"
}
hook_reject_keeps_allowed_commits() {
  fact 2 x >"$B/knowledge/facts/f1.md"; commit_fixture "$B" "fact one"
  echo more >>"$B/agents/AGENTS.md"; commit_fixture "$B" "rules edit"
  fact 2 z >"$B/knowledge/facts/f2.md"; commit_fixture "$B" "fact two"
  sync "$B"
  check "${FUNCNAME[0]} fact one on main" server_has_msg "fact one"
  check "${FUNCNAME[0]} fact two on main" server_has_msg "fact two"
  check "${FUNCNAME[0]} rules edit not on main" bash -c "! git -C '$server' log main --format=%s | grep -qx 'rules edit'"
  check "${FUNCNAME[0]} rules edit on conflict" conflict_has_msg "rules edit"
  check "${FUNCNAME[0]} alert recorded" alerted
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} B main equals server" test "$(git -C "$B" rev-parse HEAD)" = "$(server_main)"
  check "${FUNCNAME[0]} reports original rejection" grep -qF 'agents may not make change M to agents/AGENTS.md' "$scratch/sync.out"
}

hook_reject_replays_code_commits() {
  # Agent keys may push code, so managed recovery replays a code commit with a rename and a delete.
  printf 'tool v1\n' >"$A/tool.sh"
  printf 'old notes\n' >"$A/old.md"
  commit_fixture "$A" "code seed"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  git -C "$B" pull -q --ff-only origin main >/dev/null 2>&1
  mkdir -p "$B/bin"
  git -C "$B" mv tool.sh bin/tool.sh
  git -C "$B" rm -q old.md
  printf 'brand new script\n' >"$B/new.sh"
  commit_fixture "$B" "code change"
  echo more >>"$B/agents/AGENTS.md"; commit_fixture "$B" "rules edit"
  sync "$B"
  check "${FUNCNAME[0]} code change on main" server_has_msg "code change"
  check "${FUNCNAME[0]} rename on main" git -C "$server" cat-file -e main:bin/tool.sh
  check "${FUNCNAME[0]} delete on main" bash -c "! git -C '$server' cat-file -e main:old.md 2>/dev/null"
  check "${FUNCNAME[0]} rules edit on conflict" conflict_has_msg "rules edit"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
}

check_local_recovery() {
  local original="$1" reason="$2" saved="refs/knowledge-sync/conflict/$1"
  sync "$B"
  check "local recovery reports $reason" grep -qF "$reason" "$scratch/sync.out"
  check "local recovery names the saved ref" grep -qF "$saved" "$scratch/sync.out"
  check "local recovery saves the original tip" test "$(git -C "$B" rev-parse --verify -q "$saved")" = "$original"
  check "local recovery creates no server conflict ref" test -z "$(conflict_ref)"
  check "local recovery exits 1" test "$code" -eq 1
  check "local recovery leaves both main tips equal" test "$(git -C "$B" rev-parse HEAD)" = "$(server_main)"
}

local_only_rejection_wording() (
  # shellcheck source=knowledge-sync/lib/sync-managed.sh
  source "$ROOT/knowledge-sync/lib/sync-managed.sh"
  local prefix='remote: knowledge: commit abcdef123456'
  check "0.2.0 author rejection stays local" sync_managed_local_only_rejection \
    "$prefix has an unauthorized author email for agent"
  check "0.2.0 committer rejection stays local" sync_managed_local_only_rejection \
    "$prefix has an unauthorized committer email for agent"
  check "0.2.0 secret rejection stays local" sync_managed_local_only_rejection \
    "$prefix: private.md looks like a private key. Remove it and push again"
  check "0.1.4 author rejection stays local" sync_managed_local_only_rejection \
    "$prefix has author wrong@example.test, expected sync@example.test"
  check "0.1.4 committer rejection stays local" sync_managed_local_only_rejection \
    "$prefix has committer wrong@example.test, expected sync@example.test"
  check "0.1.4 secret rejection stays local" sync_managed_local_only_rejection \
    "$prefix: private.md looks like a private key. The repo mirrors to GitHub; remove it and push again"
  check "path rejection can use a conflict branch" not sync_managed_local_only_rejection \
    "$prefix: agents may not make change M to agents/AGENTS.md"
  require_no_failures
)

identity_rejection_keeps_original_locally() {
  fact 2 x >"$B/knowledge/facts/committer.md"
  GIT_COMMITTER_EMAIL=wrong@example.test commit_fixture "$B" "wrong committer"
  fact 2 x >"$B/knowledge/facts/identity.md"
  GIT_AUTHOR_EMAIL=wrong@example.test commit_fixture "$B" "wrong author"
  fact 2 y >"$B/knowledge/facts/good.md"
  commit_fixture "$B" "good fact"
  check_local_recovery "$(git -C "$B" rev-parse HEAD)" "unauthorized author email"
  check "identity recovery keeps good fact" server_has_msg "good fact"
  check "identity recovery skips unauthorized author" not server_has_msg "wrong author"
  check "identity recovery skips unauthorized committer" not server_has_msg "wrong committer"
}

secret_rejection_keeps_original_locally() {
  fact 2 '-----BEGIN PRIVATE KEY-----' >"$B/knowledge/facts/private.md"
  commit_fixture "$B" "credential marker"
  fact 2 x >"$B/knowledge/facts/good.md"
  commit_fixture "$B" "good fact"
  check_local_recovery "$(git -C "$B" rev-parse HEAD)" "looks like a private key"
  check "secret recovery keeps good fact" server_has_msg "good fact"
  check "secret recovery skips credential marker" not server_has_msg "credential marker"
  check "secret recovery output omits the marker" not grep -qF -- '-----BEGIN PRIVATE KEY-----' "$scratch/sync.out"
}

binary_secret_rejection_keeps_good_commits() { # the replay gate scans binary files as the server does
  fact 2 x >"$B/knowledge/facts/good.md"; commit_fixture "$B" "good fact"
  printf 'a\0\ngh''p_%036d\n' 0 >"$B/blob.bin"; commit_fixture "$B" "binary marker"
  sync "$B"
  check "${FUNCNAME[0]} keeps good fact" server_has_msg "good fact"
  check "${FUNCNAME[0]} skips the binary" not server_has_msg "binary marker"
}

rebase_conflict_reports_backup_rejection() {
  echo A >>"$A/knowledge/inbox/i.md"
  commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"
  GIT_COMMITTER_EMAIL=wrong@example.test commit_fixture "$B" "inbox B"
  check_local_recovery "$(git -C "$B" rev-parse HEAD)" "unauthorized committer email"
}
invalid_fact_does_not_block_good_fact() {
  fact 2 x >"$B/knowledge/facts/good.md"; commit_fixture "$B" "good fact"
  printf 'no frontmatter\n' >"$B/knowledge/facts/bad.md"; commit_fixture "$B" "bad fact"
  sync "$B"
  check "${FUNCNAME[0]} good on main" server_has_msg "good fact"
  check "${FUNCNAME[0]} bad not on main" bash -c "! git -C '$server' log main --format=%s | grep -qx 'bad fact'"
  check "${FUNCNAME[0]} bad on conflict" conflict_has_msg "bad fact"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
}
untracked_files_exit_2_untouched() {
  echo A >"$A/knowledge/inbox/new.md"; commit_fixture "$A" "inbox new"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo mine >"$B/knowledge/inbox/new.md"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} file kept" grep -qx mine "$B/knowledge/inbox/new.md"
  check "${FUNCNAME[0]} no alert" test ! -s "$calls"
}
two_recoveries_two_branches() {
  # A wrapper hook that also refuses any main push containing a commit titled "poison",
  # so the commit passes the client filter but is rejected again after the first recovery.
  mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.orig"
  cat >"$server/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
input="$(cat)"
printf '%s\n' "$input" | "$here/pre-receive.orig" || exit 1
while read -r old new ref; do
  [ "$ref" = refs/heads/main ] || continue
  if git log --format=%s "$old..$new" | grep -qx poison; then
    echo "knowledge: poison commit" >&2
    exit 1
  fi
done <<<"$input"
HOOK
  chmod +x "$server/hooks/pre-receive"
  fact 2 x >"$B/knowledge/facts/f.md"; commit_fixture "$B" "poison"
  sync "$B"
  check "${FUNCNAME[0]} two branches" test "$(conflict_ref | wc -l)" -eq 2
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} not on main" bash -c "! git -C '$server' log main --format=%s | grep -qx poison"
  check "${FUNCNAME[0]} B main equals server" test "$(git -C "$B" rev-parse HEAD)" = "$(server_main)"
}
long_offline_rebase() {
  local i
  for i in $(seq 1 30); do
    fact 1 "a$i" >"$A/knowledge/facts/a-$i.md"; commit_fixture "$A" "A fact $i"
    fact 1 "b$i" >"$B/knowledge/facts/b-$i.md"; commit_fixture "$B" "B fact $i"
  done
  git -C "$A" push -q origin main >/dev/null 2>&1
  sync "$B"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} 60 fact commits" test "$(git -C "$server" log main --format=%s | grep -c ' fact ')" -eq 60
}
offline_exit_2_nothing_lost() {
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  local head
  head="$(git -C "$B" rev-parse HEAD)"
  git -C "$B" remote set-url origin "file://$scratch/nonexistent.git"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
}
offline_after_fetch_push_fails_exit_2() {
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  local head
  head="$(git -C "$B" rev-parse HEAD)"
  git -C "$B" remote set-url --push origin "file://$scratch/nonexistent.git"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
}
dirty_tree_exit_2() {
  echo dirty >>"$B/knowledge/inbox/i.md"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} change kept" grep -q dirty "$B/knowledge/inbox/i.md"
}
runs_installer_when_rules_change() {
  stub install-agent-instructions
  echo rules >>"$A/agents/AGENTS.md"; commit_fixture "$A" "rules"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  sync "$B"
  check "${FUNCNAME[0]} called unattended" grep -q '^install-agent-instructions ||1$' "$calls"
  echo host >>"$A/agents/machines/testhost.md"; commit_fixture "$A" "host rules"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  : >"$calls"
  sync "$B"
  check "${FUNCNAME[0]} machine file triggers" grep -q '^install-agent-instructions ' "$calls"
}
no_installer_when_only_facts_change() {
  stub install-agent-instructions
  fact 2 x >"$A/knowledge/facts/b.md"; commit_fixture "$A" "fact b"
  git -C "$A" push -q origin main >/dev/null 2>&1
  sync "$B"
  check "${FUNCNAME[0]}" test ! -s "$calls"
  check "${FUNCNAME[0]} synced" test -f "$B/knowledge/facts/b.md"
}
no_installer_installed_is_fine() {
  echo rules >>"$A/agents/AGENTS.md"; commit_fixture "$A" "rules"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  sync "$B"
  check "${FUNCNAME[0]}" test "$code" -eq 0
}
alert_falls_back_to_notify_send() {
  stub notify-send
  # shellcheck source=/dev/null
  . "$ROOT/knowledge-sync/lib/alert.sh"
  KNOWLEDGE_ALERT_COMMAND="$scratch/absent" knowledge_alert id "A title" "A body"
  check "${FUNCNAME[0]}" grep -q '^notify-send -a|' "$calls"
}
not_grep() { ! grep -q "$@"; }
recording_hook() {
  cat >"$1" <<'HOOK'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$@" >>"$ALERT_LOG"
HOOK
  chmod +x "$1"
}
alert_uses_command_from_env() {
  recording_hook "$scratch/alert hook"
  git -C "$B" config --local knowledge.alertCommand false
  # shellcheck source=/dev/null
  . "$ROOT/knowledge-sync/lib/alert.sh"
  (cd "$B" && KNOWLEDGE_ALERT_COMMAND="$scratch/alert hook" ALERT_LOG="$calls" knowledge_alert knowledge:x "A title" "A body; \$(literal)")
  # shellcheck disable=SC2016 # the body must arrive as literal text, never expanded
  check "${FUNCNAME[0]}" grep -qxF 'knowledge:x|A title|A body; $(literal)' "$calls"
  check "${FUNCNAME[0]} no notify-send" not_grep '^notify-send' "$calls"
}
alert_uses_command_from_git_config() {
  recording_hook "$scratch/alert hook"
  git -C "$B" config --local knowledge.alertCommand "$scratch/alert hook"
  # shellcheck source=/dev/null
  . "$ROOT/knowledge-sync/lib/alert.sh"
  (cd "$B" && ALERT_LOG="$calls" knowledge_alert knowledge:sync-stuck T B)
  check "${FUNCNAME[0]}" grep -qxF 'knowledge:sync-stuck|T|B' "$calls"
}
alert_falls_back_when_the_command_hangs() {
  recording_notify
  # shellcheck disable=SC2088 # Git expands the path when the alert reads it
  git -C "$B" config --local knowledge.alertCommand "~/hang"
  printf '#!/usr/bin/env bash\nexec tail -f /dev/null\n' >"$HOME/hang"
  chmod +x "$HOME/hang"
  # shellcheck source=/dev/null
  . "$ROOT/knowledge-sync/lib/alert.sh"
  local began=$SECONDS
  (cd "$B" && PATH="$stubs:$PATH" KNOWLEDGE_ALERT_TIMEOUT=1 knowledge_alert knowledge:x "Hung title" B)
  check "${FUNCNAME[0]}" grep -q 'Hung title' "$calls"
  check "${FUNCNAME[0]} waited for the command, then gave up" test "$((SECONDS - began >= 1 && SECONDS - began < 20))" -eq 1
}
alert_reports_a_failed_delivery() {
  # shellcheck source=/dev/null
  . "$ROOT/knowledge-sync/lib/alert.sh"
  local rc=0
  PATH="/usr/bin-none" knowledge_alert id t b 2>/dev/null || rc=$?
  check "${FUNCNAME[0]}" test "$rc" -ne 0
}

recording_notify() { # notify-send stub that records every argument
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s"\nexit 0\n' "$calls" >"$stubs/notify-send"
  chmod +x "$stubs/notify-send"
}
no_alert_for_inbox_proposals() {
  # knowledge-auto-approve handles the inbox and alerts when it cannot; a sync stays quiet.
  recording_notify
  echo two >"$A/knowledge/inbox/j.md"; commit_fixture "$A" "second proposal"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  : >"$calls"
  KNOWLEDGE_HOSTNAME=testhost sync "$B"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} silent" test ! -s "$calls"
}
host_from_settings_without_env() {
  # A change to the configured host's machine file triggers the opted-in installer.
  stub install-agent-instructions
  echo host >"$A/agents/machines/config-host-x.md"; commit_fixture "$A" "config host rules"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  jq '.host = "config-host-x"' "$managed_config" >"$scratch/selected-host.json"
  : >"$calls"
  (unset KNOWLEDGE_HOSTNAME; managed_config="$scratch/selected-host.json" sync "$B"; exit "$code")
  check "${FUNCNAME[0]} host from config" grep -q '^install-agent-instructions ' "$calls"
}

symlink_commit_set_aside_once() {
  local before="$failures"
  fact 2 x >"$B/knowledge/facts/good.md"; commit_fixture "$B" "good fact"
  ln -s ../facts/good.md "$B/knowledge/inbox/link.md"; commit_fixture "$B" "inbox link"
  sync "$B"
  check "${FUNCNAME[0]} good on main" server_has_msg "good fact"
  check "${FUNCNAME[0]} link on conflict" conflict_has_msg "inbox link"
  check "${FUNCNAME[0]} one conflict branch" test "$(conflict_ref | wc -l)" -eq 1
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  # It failed once without a cause on record.
  ((failures == before)) || { cat "$scratch/sync.out" && git -C "$B" log --all --graph --oneline && git -C "$server" log --all --graph --oneline; }
}
copy_like_commit_kept_as_hook_sees_it() {
  # Modify a.md and add c.md holding a.md's old content: -C would call c.md a copy (refused),
  # the hook's -M sees an add and a modify (allowed). The client must agree with the hook.
  cp "$B/knowledge/facts/a.md" "$B/knowledge/facts/c.md"
  fact 3 changed >"$B/knowledge/facts/a.md"; commit_fixture "$B" "copy-like"
  echo more >>"$B/agents/AGENTS.md"; commit_fixture "$B" "rules edit"
  sync "$B"
  check "${FUNCNAME[0]} copy-like on main" server_has_msg "copy-like"
  check "${FUNCNAME[0]} rules edit on conflict" conflict_has_msg "rules edit"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
}

slow_ssh() { # slow_ssh DIR: point DIR's origin at an ssh remote whose ssh just hangs
  printf '#!/usr/bin/env bash\nsleep 30\n' >"$stubs/slow-ssh"
  chmod +x "$stubs/slow-ssh"
  git -C "$1" config core.sshCommand "$stubs/slow-ssh"
}
fetch_times_out_exit_2() {
  slow_ssh "$B"
  git -C "$B" remote set-url origin "ssh://server.invalid/x.git"
  local start=$SECONDS
  KNOWLEDGE_NET_TIMEOUT=2 sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} within the timeout" test "$((SECONDS - start))" -lt 10
}
push_times_out_exit_2() {
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  local head
  head="$(git -C "$B" rev-parse HEAD)"
  slow_ssh "$B"
  git -C "$B" remote set-url --push origin "ssh://server.invalid/x.git"
  local start=$SECONDS
  KNOWLEDGE_NET_TIMEOUT=2 sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} within the timeout" test "$((SECONDS - start))" -lt 10
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
}

held_lock_exits_0_untouched() {
  echo A >"$A/knowledge/inbox/new.md"; commit_fixture "$A" "inbox new"
  git -C "$A" push -q origin main >/dev/null 2>&1
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  local head server_before lock_fd
  head="$(git -C "$B" rev-parse HEAD)"
  server_before="$(server_main)"
  exec {lock_fd}>>"$B/.git/knowledge.lock"
  flock -n "$lock_fd"
  KNOWLEDGE_SYNC_LOCKED=1 sync "$B"
  exec {lock_fd}>&-
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} says why" grep -q 'is running' "$scratch/sync.out"
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
  check "${FUNCNAME[0]} server unchanged" test "$(server_main)" = "$server_before"
  check "${FUNCNAME[0]} no fetch" bash -c "! git -C '$B' rev-parse -q --verify origin/main >/dev/null || [ \"\$(git -C '$B' rev-parse origin/main)\" != '$server_before' ]"
  check "${FUNCNAME[0]} no fail count" test ! -e "$B/.git/knowledge-sync.fail-count"
  sync "$B"
  check "${FUNCNAME[0]} runs once the lock is free" server_has_msg "fact b"
}
untracked_file_appearing_after_start_check_is_kept() {
  echo A >"$A/knowledge/inbox/new.md"; commit_fixture "$A" "inbox new"
  git -C "$A" push -q origin main >/dev/null 2>&1
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  local head
  head="$(git -C "$B" rev-parse HEAD)"
  # The fetch creates the file, after knowledge-sync's start check has passed.
  printf '#!/usr/bin/env bash\necho mine >"%s/knowledge/inbox/new.md"\nexec git-upload-pack "$@"\n' "$B" >"$stubs/racing-upload-pack"
  chmod +x "$stubs/racing-upload-pack"
  git -C "$B" config remote.origin.uploadpack "$stubs/racing-upload-pack"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} file kept" grep -qx mine "$B/knowledge/inbox/new.md"
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
  check "${FUNCNAME[0]} no conflict branch" test -z "$(conflict_ref)"
  check "${FUNCNAME[0]} no rebase left" test ! -d "$B/.git/rebase-merge" -a ! -d "$B/.git/rebase-apply"
}
untracked_file_outside_knowledge_is_kept() {
  echo A >"$A/notes.txt"; commit_fixture "$A" "notes"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  fact 2 x >"$B/knowledge/facts/b.md"; commit_fixture "$B" "fact b"
  echo mine >"$B/notes.txt"
  local head
  head="$(git -C "$B" rev-parse HEAD)"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} file kept" grep -qx mine "$B/notes.txt"
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$B" rev-parse HEAD)" = "$head"
  check "${FUNCNAME[0]} no conflict branch" test -z "$(conflict_ref)"
}
# A server that cannot run its checks says so; the client keeps everything and waits.
count_server_pushes() { # [N]: record each push; on push N the real hook cannot run its checks
  mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
  cat >"$server/hooks/pre-receive" <<EOF
#!/bin/sh
echo >>"$scratch/pushes"
[ "\$(wc -l <"$scratch/pushes")" -ne ${1:-0} ] || export TMPDIR=/nonexistent
exec "\$(dirname "\$0")/pre-receive.real"
EOF
  chmod +x "$server/hooks/pre-receive"
  : >"$scratch/pushes"
}
stops_and_alerts_on_third() { # LABEL: three runs against a server that cannot check the push
  local head main i
  head="$(git -C "$B" rev-parse HEAD)" main="$(server_main)"
  recording_notify
  : >"$calls"
  count_server_pushes
  for i in 1 2; do sync "$B"; done
  check "$1 no alert after 2 runs" not_grep 'Knowledge sync stuck' "$calls"
  sync "$B"
  check "$1 alerts on the 3rd run" grep -qF 'Knowledge sync stuck on testhost' "$calls"
  check "$1 pushes once a run" test "$(wc -l <"$scratch/pushes")" -eq 3
  check "$1 exit 2" test "$code" -eq 2
  check "$1 says the commits are kept" grep -qF 'local commits kept' "$scratch/sync.out"
  check "$1 keeps local main" test "$(git -C "$B" rev-parse HEAD)" = "$head"
  check "$1 leaves the server main" test "$(server_main)" = "$main"
  check "$1 makes no conflict branch" test -z "$(conflict_ref)$(git -C "$B" for-each-ref refs/knowledge-sync)"
}
server_problem_keeps_local_commits() {
  git -C "$B" config color.remote always
  fact 2 x >"$B/knowledge/facts/good.md"
  commit_fixture "$B" "good fact"
  cat >"$stubs/awk" <<EOF
#!/bin/sh
case "\$*" in *"fact has no frontmatter"*) exit 3 ;; esac
exec "$(real_command awk)" "\$@"
EOF
  chmod +x "$stubs/awk"
  LANGUAGE=de stops_and_alerts_on_third "${FUNCNAME[0]}"
  rm "$stubs/awk"
  sync "$B"
  check "${FUNCNAME[0]} delivers once the server works" server_has_msg "good fact"
}
replayed_push_server_problem_keeps_commits() { # a normal refusal, recovered, then a server problem
  fact 2 x >"$B/knowledge/facts/good.md" && commit_fixture "$B" "good fact"
  echo more >>"$B/agents/AGENTS.md" && commit_fixture "$B" "rules edit"
  count_server_pushes 3
  sync "$B"
  check "${FUNCNAME[0]} stops" grep -q 'local commits kept' "$scratch/sync.out"
  check "${FUNCNAME[0]} keeps the replayed fact" test "$(git -C "$B" log --format=%s origin/main..HEAD)" = "good fact"
}
# The one bad commit that gets the phrase too: an approval whose decision file is a folder.
folder_decision_stops_each_run() {
  local id=20261029-m1-p
  printf -- '---\nkind: proposal\nid: %s\ntarget: skill:a:b\n---\n## Decision\ntext\n' "$id" >"$A/knowledge/inbox/$id.md"
  commit_fixture "$A" proposal
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  git -C "$B" pull -q
  git -C "$B" rm -q "knowledge/inbox/$id.md"
  mkdir -p "$B/knowledge/decisions/$id.md"
  echo x >"$B/knowledge/decisions/$id.md/x"
  commit_fixture "$B" "Approve $id"
  KNOWLEDGE_ROLE=approver stops_and_alerts_on_third "${FUNCNAME[0]}"
}

stuck_alert_every_third_exit_2() {
  recording_notify
  : >"$calls"
  git -C "$B" remote set-url origin "file://$scratch/nonexistent.git"
  local count="$B/.git/knowledge-sync.fail-count"
  sync "$B"; sync "$B"
  check "${FUNCNAME[0]} counts" test "$(cat "$count")" = 2
  check "${FUNCNAME[0]} no alert after 2" bash -c "! grep -q 'Knowledge sync stuck' '$calls'"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} alert on 3rd" grep -qF 'Knowledge sync stuck on testhost cannot reach origin' "$calls"
  : >"$calls"
  sync "$B"; sync "$B"
  check "${FUNCNAME[0]} quiet on 4th and 5th" test ! -s "$calls"
  sync "$B"
  check "${FUNCNAME[0]} alert on 6th" grep -qF 'Knowledge sync stuck on testhost' "$calls"
  git -C "$B" remote set-url origin "file://$server"
  sync "$B"
  check "${FUNCNAME[0]} exit 0 after recovery" test "$code" -eq 0
  check "${FUNCNAME[0]} reset to 0" test "$(cat "$count")" = 0
}

undelivered_alert_keeps_the_exit_code() {
  printf '#!/usr/bin/env bash\nexit 1\n' >"$stubs/notify-send"
  chmod +x "$stubs/notify-send"
  git -C "$B" remote set-url origin "file://$scratch/nonexistent.git"
  sync "$B"; sync "$B"; sync "$B"
  check "${FUNCNAME[0]}" test "$code" -eq 2
  recording_notify
}

conflict_alert_is_retried_until_delivered() {
  printf '#!/usr/bin/env bash\nexit 1\n' >"$stubs/notify-send"
  echo A >>"$A/knowledge/inbox/i.md"; commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"; commit_fixture "$B" "inbox B"
  sync "$B"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  recording_notify
  : >"$calls"
  sync "$B"
  check "${FUNCNAME[0]} delivered later" grep -q 'rebase conflict.*saved to conflict/testhost/' "$calls"
  : >"$calls"
  sync "$B"
  check "${FUNCNAME[0]} then quiet" test ! -s "$calls"
}

conflict_alert_survives_a_failed_reset() {
  recording_notify
  echo A >>"$A/knowledge/inbox/i.md"; commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"; commit_fixture "$B" "inbox B"
  printf '#!/usr/bin/env bash\n[[ " $* " != *" reset -q --keep "* ]] || exit 1\nexec %q "$@"\n' "$(PATH="$ORIG_PATH" command -v git)" >"$stubs/git"
  chmod +x "$stubs/git"
  : >"$calls"
  sync "$B"
  rm "$stubs/git"; hash -r
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} names the saved branch" grep -q 'saved to conflict/testhost/' "$calls"
}
unwritable_conflict_alert_fails_loudly() {
  echo A >>"$A/knowledge/inbox/i.md"; commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"; commit_fixture "$B" "inbox B"
  local head; head="$(git -C "$B" rev-parse HEAD)"
  mkdir "$B/.git/knowledge-sync.alert-$head~"
  sync "$B"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} says why" grep -q 'could not queue the conflict alert' "$scratch/sync.out"
  check "${FUNCNAME[0]} keeps the commits" test "$(git -C "$B" rev-parse HEAD)" = "$head"
}
conflict_alert_is_sent_without_the_lock() {
  printf '#!/usr/bin/env bash\nif flock -n %q true; then echo free; else echo held; fi >>%q\n' "$B/.git/knowledge.lock" "$calls" >"$stubs/notify-send"
  echo A >>"$A/knowledge/inbox/i.md"; commit_fixture "$A" "inbox A"
  git -C "$A" push -q origin main >/dev/null 2>&1
  echo B >>"$B/knowledge/inbox/i.md"; commit_fixture "$B" "inbox B"
  : >"$calls"
  sync "$B"
  check "${FUNCNAME[0]}" test "$(cat "$calls")" = free
}

installer_gets_repo_and_runs_on_decisions() {
  # shellcheck disable=SC2016 # the stub expands these when it runs
  printf '#!/usr/bin/env bash\nprintf "install-agent-instructions repo=%%s unattended=%%s\\n" "${KNOWLEDGE_REPO-}" "${KNOWLEDGE_UNATTENDED-}" >>"%s"\n' "$calls" >"$stubs/install-agent-instructions"
  chmod +x "$stubs/install-agent-instructions"
  mkdir -p "$A/knowledge/decisions"
  echo "Use Yazi." >"$A/knowledge/decisions/use-yazi.md"; commit_fixture "$A" "decision"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  : >"$calls"
  sync "$B"
  check "${FUNCNAME[0]} decision triggers installer" grep -q '^install-agent-instructions ' "$calls"
  check "${FUNCNAME[0]} repo passed" grep -qxF "install-agent-instructions repo=$B unattended=1" "$calls"
}

hosted_sync() {
  code=0
  "$SYNC" --config "$hosted_config" --repo "$1" --sync manual --branch shared --remote backup >"$scratch/sync.out" 2>&1 || code=$?
}

reset_hosted_fixture() {
  rm -rf "$server" "$A" "$B"
  git init -q --bare -b shared "$server"
  git init -q -b shared "$A"
  git -C "$A" remote add backup "file://$server"
}

hosted_round_trip_and_conflict() {
  rm -f "$calls"
  stub install-agent-instructions
  reset_hosted_fixture
  mkdir -p "$A/knowledge/facts" "$A/agents"
  echo initial >"$A/agents/AGENTS.md"
  touch "$A/knowledge/facts/.gitkeep"
  commit_fixture "$A" seed

  hosted_sync "$A"
  if [ "$code" -ne 0 ]; then
    cat "$scratch/sync.out" >&2
    bad "hosted bootstrap exit 0"
    return
  fi
  check "hosted bootstrap uses selected branch" test "$(git -C "$server" rev-parse shared)" = "$(git -C "$A" rev-parse HEAD)"
  git clone -q -o backup "file://$server" "$B"
  echo right >>"$A/agents/AGENTS.md"
  commit_fixture "$A" right
  fact 2 >"$B/knowledge/facts/left.md"
  commit_fixture "$B" left
  local left
  left="$(git -C "$B" rev-parse HEAD)"
  hosted_sync "$A"
  hosted_sync "$B"
  check "hosted concurrent nonoverlapping edits sync" test "$code" -eq 0
  hosted_sync "$A"
  check "hosted second clone receives fact" test -f "$A/knowledge/facts/left.md"
  check "hosted preserves original commit ID" git -C "$A" merge-base --is-ancestor "$left" HEAD
  check "hosted rule changes skip instruction generation" test ! -e "$calls"

  echo next-right >>"$A/agents/AGENTS.md"
  commit_fixture "$A" next-right
  hosted_sync "$A"
  echo next-left >>"$B/agents/AGENTS.md"
  commit_fixture "$B" next-left
  left="$(git -C "$B" rev-parse HEAD)"
  hosted_sync "$B"
  check "hosted conflict exits 2" test "$code" -eq 2
  check "hosted conflict retains local HEAD" test "$(git -C "$B" rev-parse HEAD)" = "$left"
  check "hosted conflict leaves clean checkout" test -z "$(git -C "$B" status --porcelain)"
  check "hosted conflict skips conflict branches and alerts" test ! -e "$calls"
  check "hosted remote has only its selected branch" test "$(git -C "$server" for-each-ref --format='%(refname)')" = refs/heads/shared

  git -C "$B" reset -q --keep backup/shared
  git -C "$A" push -q backup HEAD:refs/heads/other
  git -C "$server" update-ref -d refs/heads/shared
  hosted_sync "$B"
  check "hosted refuses remote with a different branch" test "$code" -eq 2
  check "hosted refuses to seed a nonempty remote" test "$(git -C "$server" for-each-ref --format='%(refname)')" = refs/heads/other
}

hosted_retries_when_remote_moves_during_push() {
  reset_hosted_fixture
  echo seed >"$A/seed"
  commit_fixture "$A" seed
  hosted_sync "$A"
  git clone -q -o backup "file://$server" "$B"
  echo A >"$A/a"
  commit_fixture "$A" concurrent
  echo B >"$B/b"
  commit_fixture "$B" local
  local before
  before="$(git -C "$B" rev-parse HEAD)"
  cat >"$B/.git/hooks/pre-push" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
rm -- "$0"
# The client has already seen the old tip. Simulate the other clone winning the push.
git -C "$OTHER_CLONE" push -q backup shared
HOOK
  chmod +x "$B/.git/hooks/pre-push"
  OTHER_CLONE="$A" hosted_sync "$B"
  [ "$code" -eq 0 ] || cat "$scratch/sync.out" >&2
  check "hosted retries a competing push" test "$code" -eq 0
  check "hosted competing push preserves original commit" git -C "$server" merge-base --is-ancestor "$before" shared
  check "hosted competing push preserves other clone" git -C "$server" cat-file -e shared:a
}

hosted_rejection_keeps_commit_and_reason() {
  local before
  # A real receive hook deliberately refuses the push.
  git -C "$server" update-ref refs/heads/shared refs/heads/other
  printf '#!/usr/bin/env bash\nprintf "knowledge: fixture push declined\\n" >&2\nexit 1\n' >"$server/hooks/pre-receive"
  chmod +x "$server/hooks/pre-receive"
  fact 2 >"$B/knowledge/facts/unpushed.md"
  commit_fixture "$B" unpushed
  before="$(git -C "$B" rev-parse HEAD)"
  hosted_sync "$B"
  hosted_sync "$B"
  hosted_sync "$B"
  check "hosted rejects a failed push" test "$code" -eq 2
  check "hosted reports receiver reason" grep -q 'fixture push declined' "$scratch/sync.out"
  check "hosted rejected push retains HEAD" test "$(git -C "$B" rev-parse HEAD)" = "$before"
  check "hosted never runs fleet alerts" test ! -e "$calls"
}

hosted_refuses_unrelated_history_and_unavailable_remote() {
  local unrelated="$scratch/unrelated" head
  git init -q -b shared "$unrelated"
  git -C "$unrelated" remote add backup "file://$server"
  echo unrelated >"$unrelated/different"
  commit_fixture "$unrelated" independent
  head="$(git -C "$unrelated" rev-parse HEAD)"
  hosted_sync "$unrelated"
  check "hosted refuses unrelated history on selected branch" test "$code" -eq 2
  check "hosted explains how to adopt remote history" grep -q 'unrelated history' "$scratch/sync.out"
  check "hosted unrelated history preserves local commit" test "$(git -C "$unrelated" rev-parse HEAD)" = "$head"
  git -C "$unrelated" remote set-url backup "file://$scratch/unavailable.git"
  hosted_sync "$unrelated"
  check "hosted reports an unavailable remote" test "$code" -eq 2
  check "hosted unavailable remote preserves local commit" test "$(git -C "$unrelated" rev-parse HEAD)" = "$head"
}

hosted_checks_distinct_push_destination() {
  local destination="$scratch/push.git" head seed divergent
  reset_hosted_fixture
  rm -rf "$destination"
  git init -q --bare -b shared "$destination"
  echo seed >"$A/seed"
  commit_fixture "$A" seed
  seed="$(git -C "$A" rev-parse HEAD)"
  git -C "$A" push -q backup shared
  git clone -q "file://$server" "$B"
  echo fetch >"$A/fetch"
  commit_fixture "$A" upstream
  head="$(git -C "$A" rev-parse HEAD)"
  git -C "$A" push -q backup shared
  git -C "$A" remote set-url --push backup "file://$destination"

  hosted_sync "$A"
  check "hosted detects an empty push destination" test "$code" -eq 2
  check "hosted leaves an empty push destination untouched" test -z "$(git -C "$destination" for-each-ref)"

  git -C "$B" push -q "file://$destination" shared
  hosted_sync "$A"
  check "hosted detects a behind push destination" test "$code" -eq 2
  check "hosted leaves a behind push destination untouched" test "$(git -C "$destination" rev-parse shared)" = "$seed"

  echo push >"$B/push"
  commit_fixture "$B" divergent
  divergent="$(git -C "$B" rev-parse HEAD)"
  git -C "$B" push -q "file://$destination" shared
  hosted_sync "$A"
  check "hosted detects a divergent push destination" test "$code" -eq 2
  check "hosted preserves the divergent tip" test "$(git -C "$destination" rev-parse shared)" = "$divergent"
  check "hosted preserves the fetched tip locally" test "$(git -C "$A" rev-parse HEAD)" = "$head"

  git -C "$A" push -q --force-with-lease="refs/heads/shared:$divergent" backup shared
  hosted_sync "$A"
  check "hosted accepts a matching push destination" test "$code" -eq 0
}

sync_off_explains_manual_setup() {
  code=0
  "$SYNC" --config "$hosted_config" --repo "$scratch/missing-checkout" >"$scratch/sync.out" 2>&1 || code=$?
  check "off mode exits 0 without a checkout" test "$code" -eq 0
  check "off mode reports no delivery" grep -q 'sync is off' "$scratch/sync.out"
  check "off mode explains manual setup" grep -q 'agent-knowledge setup --sync manual' "$scratch/sync.out"
}

local_only_rejection_wording
sync_off_explains_manual_setup
fresh
hosted_round_trip_and_conflict
if [ "$failures" -eq 0 ]; then
  hosted_rejection_keeps_commit_and_reason
  hosted_retries_when_remote_moves_during_push
  hosted_refuses_unrelated_history_and_unavailable_remote
  hosted_checks_distinct_push_destination
fi

managed_rename_says_how_to_follow() { # the selected branch is a setting, so the sync stops and says how
  git -C "$server" branch -m main master; sync "$B"; check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} says how" grep -qF 'run git branch -m main master, then agent-knowledge setup --branch master' "$scratch/sync.out"; }
for fn in managed_rename_says_how_to_follow push_local_fact pull_remote_fact non_ff_retries_after_rebase \
  rebase_conflict_moves_commits_to_conflict_branch managed_recovery_keeps_head_changed_during_backup hook_reject_keeps_allowed_commits hook_reject_replays_code_commits \
  identity_rejection_keeps_original_locally secret_rejection_keeps_original_locally binary_secret_rejection_keeps_good_commits \
  rebase_conflict_reports_backup_rejection invalid_fact_does_not_block_good_fact \
  untracked_files_exit_2_untouched two_recoveries_two_branches \
  long_offline_rebase offline_exit_2_nothing_lost offline_after_fetch_push_fails_exit_2 \
  dirty_tree_exit_2 runs_installer_when_rules_change no_installer_when_only_facts_change \
  no_installer_installed_is_fine alert_falls_back_to_notify_send alert_falls_back_when_the_command_hangs alert_reports_a_failed_delivery undelivered_alert_keeps_the_exit_code \
  alert_uses_command_from_env alert_uses_command_from_git_config \
  no_alert_for_inbox_proposals host_from_settings_without_env \
  symlink_commit_set_aside_once copy_like_commit_kept_as_hook_sees_it \
  fetch_times_out_exit_2 push_times_out_exit_2 held_lock_exits_0_untouched \
  untracked_file_appearing_after_start_check_is_kept untracked_file_outside_knowledge_is_kept \
  server_problem_keeps_local_commits folder_decision_stops_each_run replayed_push_server_problem_keeps_commits stuck_alert_every_third_exit_2 conflict_alert_is_retried_until_delivered conflict_alert_survives_a_failed_reset conflict_alert_is_sent_without_the_lock unwritable_conflict_alert_fails_loudly installer_gets_repo_and_runs_on_decisions; do
  with_fresh_repo "$fn"
done

require_no_failures
printf 'all passed\n'
