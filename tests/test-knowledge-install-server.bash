#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL="$ROOT/knowledge-server/install-server.sh"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
OWNER_EMAIL='installer@example.test'
export GIT_AUTHOR_NAME='Synthetic Installer' GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME='Synthetic Installer' GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=owner

fakeroot="$scratch/root"
repo="$fakeroot/var/lib/knowledge-git/knowledge.git"
akeys="$fakeroot/var/lib/knowledge-git/.ssh/authorized_keys"
keys="$scratch/keys"
mkdir -p "$keys"
ssh-keygen -q -t ed25519 -N '' -C agent@demo-client -f "$scratch/agent"
ssh-keygen -q -t ed25519 -N '' -C owner@x -f "$scratch/owner"
ssh-keygen -q -t ed25519 -N '' -C approver@demo-client -f "$scratch/approver"
cp "$scratch/agent.pub" "$keys/demo-client.pub"
cp "$scratch/owner.pub" "$keys/owner.pub"
read -r agent_type agent_blob _ <"$scratch/agent.pub"
read -r approver_type approver_blob _ <"$scratch/approver.pub"
# Synthetic public security key with an Ed25519 public point and the standard ssh: application.
security_key='sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIJUlqvbPolT6h4QaNFHlLOD7TvNCVCAOs11q37l7C1vDAAAABHNzaDo='

key_fingerprint() {
  ssh-keygen -l -E sha256 -f "$1" | cut -d ' ' -f 2
}

conf="$scratch/server.conf"
base_conf="$scratch/base.conf"
owner_fingerprint="$(key_fingerprint "$keys/owner.pub")"
security_fingerprint="$(key_fingerprint - <<<"$security_key")"
printf 'owner_email=%s\nowner_fingerprints=%s,%s\n' "$OWNER_EMAIL" "$owner_fingerprint" "$security_fingerprint" >"$base_conf"
cp "$base_conf" "$conf"

run_install() {
  bash "$INSTALL" --root "$fakeroot" --no-account --keys "${1:-$keys}" --config "${2:-$conf}" \
    >"$scratch/install.out" 2>&1 &&
    git -C "$repo" config receive.autogc false
}

creates_bare_repo_with_hooks() {
  run_install &&
    [ "$(git -C "$repo" rev-parse --is-bare-repository)" = true ] &&
    [ "$(git -C "$repo" config knowledge.agentEmail)" = "$OWNER_EMAIL" ] &&
    [ "$(git -C "$repo" config knowledge.approverEmail)" = "$OWNER_EMAIL" ] || return 1
  local f
  for f in pre-receive post-receive; do
    cmp -s "$ROOT/knowledge-server/hooks/$f" "$repo/hooks/$f" &&
      [ "$(stat -c %a "$repo/hooks/$f")" = 755 ] || return 1
  done
  cmp -s "$ROOT/knowledge-server/hooks/receive-policy.sh" "$repo/hooks/receive-policy.sh" &&
    [ "$(stat -c %a "$repo/hooks/receive-policy.sh")" = 644 ] || return 1
  for f in fact-check.sh fact-imperative.sh agent-paths.sh secret-scan.sh proposal.sh; do
    cmp -s "$ROOT/knowledge-server/lib/$f" "$repo/hooks/$f" &&
      [ "$(stat -c %a "$repo/hooks/$f")" = 644 ] || return 1
  done
}

authorized_keys_agent_line() {
  run_install "$@" || return 1
  local want='restrict,command="knowledge-shell agent demo-client knowledge.git"'
  [ "$(grep -c 'knowledge-shell agent demo-client' "$akeys")" = 1 ] || return 1
  local line
  line="$(grep -F -- "$want " "$akeys")" && [ "$line" = "$want $agent_type $agent_blob" ]
}

authorized_keys_owner_line() {
  run_install || return 1
  [ "$(grep -c 'knowledge-shell owner owner' "$akeys")" = 1 ] || return 1
  [ "$(wc -l <"$akeys")" = 2 ] || return 1
  # Root-owned, readable by the account (sshd reads it as the user), writable by nobody else.
  [ "$(stat -c %a "$akeys")" = 644 ]
}

owner_touch_only_by_default() {
  cp "$base_conf" "$conf"
  run_install || return 1
  ! grep -q verify-required "$akeys"
}

# Each PIN test sets its own owner key and setting, then puts the defaults back.
with_owner() {
  local key="$1" setting="$2" rc=0
  cp "$keys/owner.pub" "$scratch/owner.pub.saved"
  echo "$key" >"$keys/owner.pub"
  printf '# comment\n\nowner_requires_pin=%s\n' "$setting" >>"$conf"
  run_install || rc=$?
  mv "$scratch/owner.pub.saved" "$keys/owner.pub"
  cp "$base_conf" "$conf"
  return "$rc"
}

owner_pin_adds_verify_required() {
  with_owner "$security_key owner@x" true || return 1
  grep -qxF "restrict,verify-required,command=\"knowledge-shell owner owner knowledge.git\" $security_key" "$akeys" || return 1
  # Agents never get it: their keys are plain files on unattended machines.
  ! grep 'knowledge-shell agent' "$akeys" | grep verify-required >/dev/null
}

listed_owner_keys_require_verification() {
  local listed_keys="$scratch/listed-keys" listed_conf="$scratch/listed.conf"
  local -a names=(owner-key-a owner-key-b owner-key-c)
  local -a blobs=("${security_key#* }"
    AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIBlftpxzlc3SdlOO8iPi5Mgoe/GVsOG7WN+LpfEj9CRHAAAABHNzaDo=
    AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIP8n+ynIIMT6ABwbPo+eLx8KtqAKKmgOHVWXRo1MZbD9AAAABHNzaDo=)
  local type="${security_key%% *}" fingerprints="" fingerprint i
  mkdir "$listed_keys" && cp "$scratch/agent.pub" "$listed_keys/demo-client.pub" || return 1
  for i in "${!names[@]}"; do
    printf '%s %s\n' "$type" "${blobs[i]}" >"$listed_keys/${names[i]}.pub" || return 1
    fingerprint="$(key_fingerprint "$listed_keys/${names[i]}.pub")" || return 1
    fingerprints+="${fingerprints:+,}$fingerprint"
  done
  printf 'owner_email=%s\nowner_fingerprints=%s\nowner_requires_pin=true\n' "$OWNER_EMAIL" "$fingerprints" >"$listed_conf" ||
    return 1
  authorized_keys_agent_line "$listed_keys" "$listed_conf" || return 1
  for i in "${!names[@]}"; do
    grep -qxF "restrict,verify-required,command=\"knowledge-shell owner ${names[i]} knowledge.git\" $type ${blobs[i]}" "$akeys" ||
      return 1
  done
}

owner_pin_false_is_touch_only() {
  with_owner "$security_key owner@x" false || return 1
  ! grep -q verify-required "$akeys"
}

owner_pin_needs_security_key() {
  ! with_owner "$(cat "$scratch/owner.pub")" true || return 1
  grep -q 'owner_requires_pin=true needs a security key' "$scratch/install.out"
}

bad_pin_setting_rejected() {
  ! with_owner "$security_key owner@x" maybe || return 1
  grep -q 'owner_requires_pin must be true or false' "$scratch/install.out"
}

unknown_setting_rejected() {
  echo 'owner_require_pin=true' >>"$conf"
  ! run_install || { cp "$base_conf" "$conf"; return 1; }
  cp "$base_conf" "$conf"
  grep -q 'unknown setting' "$scratch/install.out"
}

operator_selects_account_repo_and_branch() {
  cat "$base_conf" >"$conf"
  printf 'user=demo-git\nhome=/srv/demo-git\nrepo=sample.git\nbranch=team/main\nallowed_from=192.0.2.10/32\n' >>"$conf"
  printf 'agent_email=agent@example.test\napprover_email=approver@example.test\n' >>"$conf"
  local rc=0 installed="$fakeroot/srv/demo-git/sample.git"
  bash "$INSTALL" --root "$fakeroot" --no-account --keys "$keys" --config "$conf" >"$scratch/install.out" 2>&1 || rc=$?
  cp "$base_conf" "$conf"
  [ "$rc" = 0 ] &&
    [ "$(git -C "$installed" symbolic-ref HEAD)" = refs/heads/team/main ] &&
    [ "$(git -C "$installed" config knowledge.ownerEmail)" = "$OWNER_EMAIL" ] &&
    [ "$(git -C "$installed" config knowledge.agentEmail)" = agent@example.test ] &&
    [ "$(git -C "$installed" config knowledge.approverEmail)" = approver@example.test ] &&
    grep -qF 'restrict,from="192.0.2.10/32",command="knowledge-shell agent demo-client sample.git"' \
      "$fakeroot/srv/demo-git/.ssh/authorized_keys"
}

# account_stubs EXISTS: id, useradd, usermod and chown stubs that log to $scratch/account.log.
account_stubs() {
  local bin="$scratch/account-bin" c
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\nexit %s\n' "$([ "$1" = yes ] && echo 0 || echo 1)" >"$bin/id"
  for c in useradd usermod chown; do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"%s"\n' "$c" "$scratch/account.log" >"$bin/$c"
  done
  chmod +x "$bin"/*
  : >"$scratch/account.log"
  echo "$bin"
}

rerun_corrects_existing_account() {
  local bin
  bin="$(account_stubs yes)"
  PATH="$bin:$PATH" bash "$INSTALL" --root "$fakeroot" --keys "$keys" --config "$conf" \
    >"$scratch/install.out" 2>&1 || return 1
  grep -qx 'usermod --home /var/lib/knowledge-git --shell /usr/bin/git-shell knowledge-git' "$scratch/account.log" &&
    ! grep -q '^useradd' "$scratch/account.log"
}

new_account_is_created() {
  local bin
  bin="$(account_stubs no)"
  PATH="$bin:$PATH" bash "$INSTALL" --root "$fakeroot" --keys "$keys" --config "$conf" \
    >"$scratch/install.out" 2>&1 || return 1
  grep -qx 'useradd --system --home-dir /var/lib/knowledge-git --no-create-home --shell /usr/bin/git-shell knowledge-git' "$scratch/account.log" &&
    ! grep -q '^usermod' "$scratch/account.log"
}

rerun_is_idempotent() {
  run_install || return 1
  local before after
  before="$(cat "$akeys"; ls "$repo/hooks"; git -C "$repo" config -l)"
  run_install || return 1
  after="$(cat "$akeys"; ls "$repo/hooks"; git -C "$repo" config -l)"
  [ "$before" = "$after" ]
}

existing_repo_content_kept() {
  run_install || return 1
  local w="$scratch/w"
  rm -rf "$w"
  git init -q -b main "$w"
  echo hi >"$w/f"
  git -C "$w" add f
  git -C "$w" commit -q -m c
  git -C "$w" push -q "$repo" main
  local sha
  sha="$(git -C "$repo" rev-parse main)"
  run_install || return 1
  [ "$(git -C "$repo" rev-parse main)" = "$sha" ]
}

mirror_setup() {
  rm -rf "$scratch/gh.git" "$scratch/w2"
  run_install || return 1
  [ -z "$(git -C "$repo" remote)" ] || return 1
  git init -q --bare -b main "$scratch/gh.git"
  git -C "$scratch/gh.git" config receive.autogc false
  git init -q -b main "$scratch/w2"
  echo hi >"$scratch/w2/f"
  git -C "$scratch/w2" add f
  git -C "$scratch/w2" commit -q -m c
}

post_receive_mirrors_when_remote_configured() {
  mirror_setup || return 1
  git -C "$repo" remote add mirror "$scratch/gh.git"
  git -C "$scratch/w2" push -q "$repo" main
  [ "$(git -C "$scratch/gh.git" rev-parse main)" = "$(git -C "$scratch/w2" rev-parse main)" ]
}

post_receive_noop_without_mirror() {
  mirror_setup || return 1
  git -C "$scratch/w2" push -q "$repo" main || return 1
  [ ! -s "$repo/mirror.log" ]
}

post_receive_mirror_push_times_out() {
  mirror_setup || return 1
  local slow="$scratch/slow-ssh"
  printf '#!/usr/bin/env bash\nsleep 30\n' >"$slow"
  chmod +x "$slow"
  git -C "$repo" remote add mirror "ssh://mirror.invalid/x.git"
  git -C "$repo" config core.sshCommand "$slow"
  git -C "$repo" config knowledge.mirrorTimeout 2
  local start=$SECONDS
  git -C "$scratch/w2" push -q "$repo" main || return 1
  ((SECONDS - start < 10)) || { echo "push took $((SECONDS - start))s" >&2; return 1; }
  grep -q 'mirror push failed' "$repo/mirror.log" && grep -q 'timed out' "$repo/mirror.log"
}

post_receive_default_timeout_is_60() {
  grep -q 'knowledge.mirrorTimeout' "$ROOT/knowledge-server/hooks/post-receive" &&
    grep -qx 'limit=60' "$ROOT/knowledge-server/hooks/post-receive"
}

# Run the real git-shell the way sshd would, from an authorized_keys command= value.
fake_ssh="$scratch/fake-ssh"
cat >"$fake_ssh" <<'FAKE'
#!/usr/bin/env bash
# fake-ssh HOST COMMAND: act like sshd with the forced command for the key in $FAKE_KEYLINE.
cmd="${*: -1}"
forced="$(sed -n 's/^restrict,command="\([^"]*\)".*/\1/p' "$FAKE_AKEYS" | head -n 1)"
SSH_ORIGINAL_COMMAND="$cmd" HOME="$FAKE_HOME" exec git-shell -c "$forced"
FAKE
chmod +x "$fake_ssh"

via_shell() { # via_shell URL
  GIT_SSH_COMMAND="$fake_ssh" FAKE_AKEYS="$akeys" FAKE_HOME="$fakeroot/var/lib/knowledge-git" \
    git ls-remote "$1" >"$scratch/ls.out" 2>"$scratch/ls.err"
}

git_shell_reaches_repo() {
  run_install || return 1
  local w="$scratch/w3"
  rm -rf "$w"
  git init -q -b main "$w"
  echo hi >"$w/f"
  git -C "$w" add f
  git -C "$w" commit -q -m c
  git -C "$w" push -q "$repo" main
  via_shell "ssh://knowledge-git@host/knowledge.git" || return 1
  grep -q 'refs/heads/main' "$scratch/ls.out" || return 1
  via_shell "knowledge-git@host:knowledge.git" &&
    grep -q 'refs/heads/main' "$scratch/ls.out"
}

git_shell_refuses_non_git_command() {
  run_install || return 1
  local forced
  forced="$(sed -n 's/^restrict,command="\([^"]*\)".*/\1/p' "$akeys" | head -n 1)"
  ! SSH_ORIGINAL_COMMAND='ls /' HOME="$fakeroot/var/lib/knowledge-git" git-shell -c "$forced" >/dev/null 2>&1
}

git_shell_refuses_wrong_repo() {
  run_install || return 1
  ! via_shell "ssh://knowledge-git@host/other.git" &&
    ! via_shell "ssh://knowledge-git@host/etc/passwd"
}

install_fails_keeping_state() { # install_fails_keeping_state NAME CONTENT [REASON]
  local old_head bad_keys="$scratch/badkeys" new_conf="$scratch/alternate.conf"
  run_install && old_head="$(git -C "$repo" symbolic-ref HEAD)" || return 1
  rm -rf "$bad_keys"
  mkdir -p "$bad_keys" &&
    cp "$repo/config" "$scratch/installed.conf" &&
    cp "$akeys" "$scratch/installed.keys" &&
    { cat "$base_conf"; printf 'branch=team/main\n'; } >"$new_conf" || return 1
  if [ -n "$2" ]; then
    cp "$keys/demo-client.pub" "$bad_keys/demo-client.pub" &&
      printf '%s\n' "$2" >"$bad_keys/$1" || return 1
  fi
  ! bash "$INSTALL" --root "$fakeroot" --no-account --keys "$bad_keys" --config "$new_conf" \
    >"$scratch/install.out" 2>&1 &&
    [ "$(git -C "$repo" symbolic-ref HEAD)" = "$old_head" ] &&
    cmp -s "$repo/config" "$scratch/installed.conf" &&
    cmp -s "$akeys" "$scratch/installed.keys" &&
    { [ -z "${3-}" ] || grep -q -- "$3" "$scratch/install.out"; }
}

# The ownership plan, one "OWNER:GROUP MODE PATH [-R]" line per entry; nothing is changed.
plan_out="$scratch/plan.out"
print_plan() { bash "$INSTALL" --root "$fakeroot" --keys "$keys" --config "$conf" --print-plan >"$plan_out" 2>&1; }
plan_line() { # plan_line PATH -> the plan line for exactly PATH
  awk -v p="$1" '$3 == p' "$plan_out"
}
plan_owner() { plan_line "$1" | awk '{print $1}'; }
plan_mode() { plan_line "$1" | awk '{print $2}'; }
H="$fakeroot/var/lib/knowledge-git"

print_plan_changes_nothing() {
  print_plan || return 1
  [ ! -e "$fakeroot" ]
}

live_plan_requires_root_settings() {
  local writable_conf="$scratch/writable.conf"
  cp "$base_conf" "$writable_conf" && chmod 666 "$writable_conf" || return 1
  ! bash "$INSTALL" --root /./ --no-account --keys "$keys" --config "$writable_conf" --print-plan >"$plan_out" 2>&1 &&
    grep -q 'must be root-owned and writable only by root' "$plan_out"
}

staged_plan_rejects_live_ssh_directory() {
  local live="$scratch/service" staged="$fakeroot$scratch/service" staged_conf="$scratch/staged.conf"
  mkdir -p "$live/.ssh" "$staged" && ln -s "$live/.ssh" "$staged/.ssh" &&
    { cat "$base_conf"; printf 'home=%s\n' "$live"; } >"$staged_conf" || return 1
  ! bash "$INSTALL" --root "$fakeroot" --no-account --keys "$keys" --config "$staged_conf" --print-plan >"$plan_out" 2>&1 &&
    grep -q 'staged SSH directory must stay under --root' "$plan_out"
}

permission_failure_keeps_authorized_keys() {
  local bin="$scratch/permission-bin" rc=0
  run_install && mkdir "$bin" && printf 'previous authorization\n' >"$akeys" || return 1
  printf "#!/usr/bin/env bash\n[[ \"\$2\" != %q ]] || exit 77\nexec %q \"\$@\"\n" \
    "$H/.ssh" "$(command -v chmod)" >"$bin/chmod" && chmod +x "$bin/chmod" || return 1
  PATH="$bin:$PATH" run_install || rc=$?
  [ "$rc" = 77 ] && grep -qxF 'previous authorization' "$akeys"
}

plan_roots_everything_but_the_object_store() {
  print_plan || return 1
  local p
  for p in "$H" "$H/.ssh" "$H/.ssh/authorized_keys" "$H/git-shell-commands" \
    "$H/git-shell-commands/knowledge-shell" "$repo/hooks" "$repo/hooks/pre-receive" \
    "$repo/hooks/post-receive" "$repo/hooks/receive-policy.sh" "$repo/hooks/fact-check.sh" "$repo/hooks/fact-imperative.sh" "$repo/hooks/agent-paths.sh" \
    "$repo/hooks/secret-scan.sh" "$repo/hooks/proposal.sh" \
    "$repo/config"; do
    [ "$(plan_owner "$p")" = root:root ] || { echo "not root-owned: $p" >&2; return 1; }
  done
  [ "$(plan_line "$repo/hooks" | awk '{print $4}')" = -R ] || return 1
  # The account owns the repo (objects, refs) and nothing above it; hooks/ is re-rooted after.
  [ "$(plan_owner "$repo")" = knowledge-git:knowledge-git ] || return 1
  [ "$(plan_line "$repo" | awk '{print $4}')" = -R ] || return 1
  [ "$(grep -n -F " $repo -R" "$plan_out" | cut -d: -f1)" -lt "$(grep -n -F " $repo/hooks -R" "$plan_out" | cut -d: -f1)" ]
}

plan_never_gives_the_account_home_or_keys() {
  print_plan || return 1
  # The only account-owned entries are the bare repo and the mirror key dir.
  [ "$(awk '$1 ~ /^knowledge-git:/ {print $3}' "$plan_out" | LC_ALL=C sort)" = \
    "$(printf '%s\n' "$H/mirror-key" "$repo" | LC_ALL=C sort)" ]
}

plan_modes_not_writable_by_account() {
  local mode path
  print_plan || return 1
  while read -r mode path; do
    [ "$(plan_mode "$path")" = "$mode" ] || { echo "not mode $mode: $path" >&2; return 1; }
  done <<EOF
0755 $H
0755 $H/.ssh
0644 $H/.ssh/authorized_keys
0755 $H/git-shell-commands
0755 $H/git-shell-commands/knowledge-shell
0755 $repo/hooks
0755 $repo/hooks/pre-receive
0644 $repo/config
0700 $H/mirror-key
EOF
}

no_account_install_applies_plan_modes() {
  run_install || return 1
  [ "$(stat -c %a "$H")" = 755 ] && [ "$(stat -c %a "$H/.ssh")" = 755 ] &&
    [ "$(stat -c %a "$repo")" = 755 ] && [ "$(stat -c %a "$repo/hooks")" = 755 ] &&
    [ "$(stat -c %a "$repo/config")" = 644 ] && [ "$(stat -c %a "$H/mirror-key")" = 700 ]
}

install_never_chowns_home_recursively() {
  # shellcheck disable=SC2016 # matching the literal script text
  ! grep -Eq 'chown +-R[^#]*\$root\$home"?( |$)' "$INSTALL"
}

authorized_keys_approver_line() {
  cp "$scratch/approver.pub" "$keys/approver-demo-client.pub"
  cp "$conf" "$scratch/conf.saved" 2>/dev/null || : >"$scratch/conf.saved"
  echo 'approver_from=192.0.2.42' >>"$conf"
  local rc=0
  run_install || rc=1
  grep -qxF "restrict,from=\"192.0.2.42\",command=\"knowledge-shell approver demo-client knowledge.git\" $approver_type $approver_blob" "$akeys" || rc=1
  # Without an address the installer refuses an approver key.
  cp "$scratch/conf.saved" "$conf"
  ! run_install || rc=1
  grep -q 'needs approver_from' "$scratch/install.out" || rc=1
  rm -f "$keys/approver-demo-client.pub"
  return "$rc"
}

# The keys are read in name order: an agent, an approver with an address, an agent without one.
three_keys_share_no_value() {
  local set="$scratch/three-keys" three_conf="$scratch/three.conf" bad
  mkdir "$set" && cp "$scratch/agent.pub" "$set/a-client.pub" && cp "$scratch/approver.pub" "$set/approver-b.pub" &&
    cp "$scratch/owner.pub" "$set/c-client.pub" && { cat "$base_conf"; echo 'approver_from=192.0.2.42'; } >"$three_conf" || return 1
  run_install "$set" "$three_conf" && [ "$(wc -l <"$akeys")" = 3 ] &&
    grep -q '^restrict,command="knowledge-shell agent a-client ' "$akeys" &&
    grep -q '^restrict,from="192.0.2.42",command="knowledge-shell approver b ' "$akeys" &&
    grep -q '^restrict,command="knowledge-shell agent c-client ' "$akeys" || return 1
  cp "$akeys" "$scratch/three.keys" || return 1
  # A bad second key ends the run, so the good first and third are not installed without it.
  for bad in '' "$approver_type" 'ssh-ed25519 AAAA x' "$agent_type $agent_blob"; do
    printf '%s\n' "$bad" >"$set/approver-b.pub"
    ! run_install "$set" "$three_conf" && grep -q 'approver-b.pub' "$scratch/install.out" &&
      cmp -s "$akeys" "$scratch/three.keys" || return 1
  done
  mv "$set/approver-b.pub" "$set/b_client.pub"
  ! run_install "$set" "$three_conf" && grep -q 'bad key file name: b_client.pub' "$scratch/install.out" &&
    cmp -s "$akeys" "$scratch/three.keys"
}

silent_ssh_keygen_refused() { # exit status 0 without a fingerprint validates no key, whatever its role
  local bin="$scratch/silent-bin" one="$scratch/one-key" one_conf="$scratch/one.conf" name
  mkdir "$bin" "$one" && printf '#!/bin/sh\ncat >/dev/null\n' >"$bin/ssh-keygen" && chmod +x "$bin/ssh-keygen" &&
    { cat "$base_conf"; echo 'approver_from=192.0.2.42'; } >"$one_conf" && run_install && cp "$akeys" "$scratch/one.keys" || return 1
  for name in demo-client approver-b owner; do
    rm -f "$one"/*.pub && cp "$scratch/owner.pub" "$one/$name.pub" || return 1
    ! PATH="$bin:$PATH" run_install "$one" "$one_conf" && cmp -s "$akeys" "$scratch/one.keys" &&
      grep -q "no fingerprint for $name.pub" "$scratch/install.out" || return 1
  done
}

check_fresh_install() {
  rm -rf "$fakeroot"
  check "$@"
}

for name in creates_bare_repo_with_hooks authorized_keys_agent_line authorized_keys_owner_line authorized_keys_approver_line \
  three_keys_share_no_value silent_ssh_keygen_refused \
  rerun_is_idempotent existing_repo_content_kept post_receive_mirrors_when_remote_configured \
  post_receive_noop_without_mirror git_shell_reaches_repo \
  git_shell_refuses_non_git_command git_shell_refuses_wrong_repo \
  print_plan_changes_nothing live_plan_requires_root_settings staged_plan_rejects_live_ssh_directory \
  plan_roots_everything_but_the_object_store plan_never_gives_the_account_home_or_keys \
  plan_modes_not_writable_by_account no_account_install_applies_plan_modes permission_failure_keeps_authorized_keys \
  install_never_chowns_home_recursively post_receive_mirror_push_times_out \
  post_receive_default_timeout_is_60 owner_touch_only_by_default owner_pin_adds_verify_required listed_owner_keys_require_verification \
  owner_pin_false_is_touch_only owner_pin_needs_security_key bad_pin_setting_rejected \
  unknown_setting_rejected operator_selects_account_repo_and_branch rerun_corrects_existing_account \
  new_account_is_created; do
  check_fresh_install "$name" "$name"
done

rerun_refuses_branch_the_repo_lacks() { # a stale branch=main must not point HEAD away from master
  run_install && git -C "$repo" fetch -q "$ROOT" HEAD:master && git -C "$repo" symbolic-ref HEAD refs/heads/master && ! run_install && grep -q 'has no main; set branch=master' "$scratch/install.out"; }
check_fresh_install rerun_refuses_branch_the_repo_lacks rerun_refuses_branch_the_repo_lacks
check_fresh_install bad_key_file_name_rejected install_fails_keeping_state Bad_Name.pub 'ssh-ed25519 AAAA x'
check_fresh_install key_with_leading_options_rejected install_fails_keeping_state h.pub 'command="x" ssh-ed25519 AAAA x'
check_fresh_install no_keys_fails install_fails_keeping_state unused ''
check_fresh_install duplicate_enrollment_keeps_installed_settings install_fails_keeping_state \
  second-client.pub "$agent_type $agent_blob second-client@demo" 'duplicate public key in second-client.pub'
check_fresh_install malformed_public_key_keeps_installed_settings install_fails_keeping_state \
  owner.pub 'ssh-ed25519 AAAA owner@x' 'invalid public key in owner.pub'
check_fresh_install mismatched_key_type_keeps_installed_settings install_fails_keeping_state \
  owner.pub "ssh-rsa $approver_blob owner@x" 'invalid public key in owner.pub'
check_fresh_install unlisted_named_owner_keeps_installed_settings install_fails_keeping_state \
  owner-key-a.pub "$approver_type $approver_blob other@demo" 'owner-key-a.pub needs its fingerprint'
check_fresh_install unlisted_legacy_owner_keeps_installed_settings install_fails_keeping_state \
  owner.pub "$approver_type $approver_blob other@demo" 'owner.pub needs its fingerprint'

require_no_failures
