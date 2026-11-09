#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088 # expected doc text holds literal backticks, $names and ~ paths
# Content tests for the docs: knowledge-sync/README.md must keep covering the operations it
# documents, and docs/rollout.md must list every cutover step.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
README="$ROOT/knowledge-sync/README.md"
ROLLOUT="$ROOT/docs/rollout.md"

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() {
  printf 'FAIL - %s\n' "$1"
  failures=$((failures + 1))
}
check() {
  local description="$1"
  shift
  if "$@"; then ok "$description"; else bad "$description"; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

lacks() { ! grep -qE "$1" "$2"; }

sync_readme_covers_operations() {
  local want
  # shellcheck disable=SC2016 # the README holds this text literally
  for want in \
    '$(git rev-parse --git-dir)/knowledge.lock' \
    'Every 5 minutes' \
    'work in a separate worktree' \
    'moves it to a conflict branch' \
    'Keep the live checkout clean'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$README"
  done
  local code
  for code in 0 1 2; do
    check "${FUNCNAME[0]} exit code row $code" grep -q "^| $code |" "$README"
  done
}

sync_readme_names_this_repo() {
  check "${FUNCNAME[0]} says the facts live in the common repo" grep -q 'common repo' "$README"
  check "${FUNCNAME[0]} no longer calls itself the repo that holds the facts" \
    lacks 'checkout of this repo|Change this repo' "$README"
  local want
  for want in --project --no-project --all 'show SLUG'; do
    check "${FUNCNAME[0]} documents $want" grep -qF -- "$want" "$README"
  done
}

not() { ! "$@"; }

# steps_in_order FILE -> the "## Step N: " headings are exactly 1..9, in order, once each.
steps_in_order() {
  local line n=0 count=0 seq_ok=1
  while IFS= read -r line; do
    count=$((count + 1))
    n="${line#\#\# Step }"
    n="${n%%:*}"
    [ "$n" -eq "$count" ] || seq_ok=0
  done < <(grep -E '^## Step [0-9]+: ' "$1")
  [ "$seq_ok" -eq 1 ] && [ "$count" -eq 9 ]
}

rollout_lists_steps() {
  local want
  check "${FUNCNAME[0]} has step headings 1 to 9, once each, in order" steps_in_order "$ROLLOUT"
  local dup="$scratch/rollout-dup.md"
  sed 's/^## Step 9: /## Step 8: /' "$ROLLOUT" >"$dup"
  check "${FUNCNAME[0]} rejects a repeated step heading" not steps_in_order "$dup"
  sed 's/^## Step 5: /## Step 6: /; s/^## Step 6: Push/## Step 5: Push/' "$ROLLOUT" >"$dup"
  check "${FUNCNAME[0]} rejects swapped step headings" not steps_in_order "$dup"
  for want in omarchy-main omarchy-basement omarchy-legion-laptop omarchy-asus-l203m \
    'knowledge-sync/install.sh' 'knowledge-server/install-server.sh' 'pkexec-queued' \
    'knowledge-semantic/deploy/install.sh' 'work/agent-knowledge-move' '/hooks' '/mcp' \
    'grok-support.md' 'backfill.md' 'old_check_accepts_project' \
    'git worktree add' 'scripts/build-plugin' 'Needs owner approval' \
    'git show b4b5d1e:knowledge-server/lib/fact-check.sh' 'knowledge-sync-receipt-before' \
    'rebuild and reinstall the plugin'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$ROLLOUT"
  done
  check "${FUNCNAME[0]} never tells anyone to use sudo" lacks '(^|[^a-z`])sudo [a-z]' "$ROLLOUT"
  check "${FUNCNAME[0]} no local tag a bundle clone lacks" lacks 'import-baseline' "$ROLLOUT"
}

# section FILE HEADING-PREFIX -> the lines from that heading up to the next heading of any level;
# a # line inside a fenced code block is not a heading
section() {
  awk -v h="$2" '
    !f && index($0, h) == 1 { f = 1; print; next }
    f && /^```/ { c = !c; print; next }
    f && !c && /^#/ { exit }
    f' "$1"
}
has() { grep -qF -- "$1" <<<"$2"; }
has_re() { grep -qE -- "$1" <<<"$2"; }

sync_readme_projects_explains_default() {
  local s
  # Joined into one line, so a phrase may wrap; matched without case, so it may start a sentence.
  s="$(section "$README" '### Projects' | tr '\n' ' ' | tr -s ' ' | tr '[:upper:]' '[:lower:]')"
  check "${FUNCNAME[0]} section found" test -n "$s"
  for want in 'no project by default' 'most facts describe a machine' 'agents usually run inside some repo' \
    'a missing tag only costs ranking' 'a wrong tag adds noise to every session in that project' \
    'knowledge-remember project'; do
    check "${FUNCNAME[0]} says $want" has "$want" "$s"
  done
  check "${FUNCNAME[0]} no relative link to a knowledge/README.md this repo lacks" \
    lacks '\]\(\.\./knowledge/README\.md' "$README"
  check "${FUNCNAME[0]} names the common repo's knowledge/README.md" \
    has 'the common repo'"'"'s `knowledge/README.md`' "$(tr '\n' ' ' <"$README" | tr -s ' ')"
}

rollout_step2_backs_up_and_undoes_in_order() {
  local s
  s="$(section "$ROLLOUT" '## Step 2: ')"
  local f
  for f in '~/.claude/settings.json' '~/.codex/hooks.json' '~/.grok/hooks/knowledge-sync.json'; do
    check "${FUNCNAME[0]} backs up $f" has "$f" "$s"
  done
  check "${FUNCNAME[0]} backs up only what exists" has 'only if it exists' "$s"
  check "${FUNCNAME[0]} undo restores links from the saved list" has 'done <~/knowledge-links-before.txt' "$s"
  check "${FUNCNAME[0]} undo does not rebuild links from the common repo" \
    not has_re 'ln -sfn "\$common/knowledge-sync/bin' "$s"
  local undo k n prev=0 order_ok=1
  # The undo's first code block, so the prose that names the same files does not count.
  undo="$(awk '/^Undo/ { u = 1 } u && /^```bash/ { f = 1; next } f && /^```$/ { exit } f' <<<"$s")"
  for k in 'claude plugin uninstall' 'codex plugin remove' 'done <~/knowledge-links-before.txt' \
    '~/knowledge-hooks-before' 'knowledge-sync-receipt-before "$receipt"'; do
    n="$(awk -v k="$k" 'index($0, k) { print NR; exit }' <<<"$undo")"
    if [ -z "$n" ] || [ "$n" -le "$prev" ]; then order_ok=0; fi
    prev="${n:-0}"
  done
  check "${FUNCNAME[0]} undo order: plugins, links, hook files, receipt" test "$order_ok" -eq 1
}

rollout_step6_rebases_and_checks() {
  local s order
  s="$(section "$ROLLOUT" '## Step 6: ')"
  order="$(grep -oE "^(git add -A|git commit|git fetch origin|git rebase origin/main|git log -1 --format='%ae %ce'|git diff --stat origin/main|bash tests/test-knowledge-content.bash|GIT_SSH_COMMAND=.* git push origin HEAD:main)" <<<"$s" |
    sed -E 's/^GIT_SSH_COMMAND=.*/push/' | awk '!seen[$0]++' | paste -sd'|')"
  check "${FUNCNAME[0]} commands in order ($order)" test "$order" = \
    "git add -A|git commit|git fetch origin|git rebase origin/main|git log -1 --format='%ae %ce'|git diff --stat origin/main|bash tests/test-knowledge-content.bash|push"
  check "${FUNCNAME[0]} names the owner email" has '7564298+ntwest@users.noreply.github.com' "$s"
  check "${FUNCNAME[0]} says why it rebases" has 'refuses a non-fast-forward' "$s"
  local f
  for f in tests/test-knowledge-install-server.bash tests/test-knowledge-pre-receive.bash \
    tests/test-knowledge-remember.bash tests/test-knowledge-review.bash \
    tests/test-knowledge-sync-install.bash tests/test-knowledge-sync.bash knowledge-semantic/tests/; do
    check "${FUNCNAME[0]} intended files name $f" has "\`$f\`" "$s"
  done
  check "${FUNCNAME[0]} wrong identity: amend with --reset-author" has 'commit --amend --reset-author' "$s"
  check "${FUNCNAME[0]} wrong identity: sets the owner identity for the amend" \
    has "git -c user.name=ntwest -c user.email=7564298+ntwest@users.noreply.github.com commit --amend --reset-author" "$s"
}

rollout_gates_before_step6() {
  local gate fix
  gate="$(section "$ROLLOUT" '### Before step 6: check every machine')"
  fix="$(section "$ROLLOUT" '### Before step 6: ship the install-agent-instructions alert fix')"
  check "${FUNCNAME[0]} machine gate exists" test -n "$gate"
  check "${FUNCNAME[0]} alert fix step exists" test -n "$fix"
  check "${FUNCNAME[0]} gate reads the knowledge-sync link" has 'readlink -f ~/.local/bin/knowledge-sync' "$gate"
  check "${FUNCNAME[0]} gate reads the receipt version" \
    has '~/.local/state/installed-components/knowledge-sync/version' "$gate"
  check "${FUNCNAME[0]} gate checks the alert lookup" has 'alert.sh' "$gate"
  check "${FUNCNAME[0]} gate covers all four" has 'all four' "$gate"
  check "${FUNCNAME[0]} recovery for a machine that was off" has 'was off during step 6' "$gate"
  check "${FUNCNAME[0]} alert fix needs owner approval" has 'Needs owner approval: yes' "$fix"
  # The labels as rollout.md writes them, at the start of a line.
  check "${FUNCNAME[0]} alert fix has a check" has_re '^Check, on each machine that has the command:$' "$fix"
  check "${FUNCNAME[0]} alert fix has an undo" has_re '^Undo: ' "$fix"
  check "${FUNCNAME[0]} alert fix says the other machines are unverified" has 'unverified' "$fix"
  check "${FUNCNAME[0]} alert fix decides with ls -l" has 'ls -l "$(command -v install-agent-instructions)"' "$fix"
  check "${FUNCNAME[0]} alert fix replaces only a plain file" \
    has 'if [ -f ~/.local/bin/install-agent-instructions ] && [ ! -L ~/.local/bin/install-agent-instructions ]; then' "$fix"
  check "${FUNCNAME[0]} alert fix applies a symlinked script in its repo" has "that repo's copy" "$fix"
  check "${FUNCNAME[0]} alert fix rebases when master moved" has 'git rebase master work/agent-knowledge-alert' "$fix"
  check "${FUNCNAME[0]} alert fix leaves the other work alone" has 'Never stash, commit or touch' "$fix"
  check "${FUNCNAME[0]} gate exempts a machine without the command" has 'exempt' "$gate"
  check "${FUNCNAME[0]} gate guards the text check" \
    has 'if iai="$(command -v install-agent-instructions)"; then' "$gate"
  check "${FUNCNAME[0]} gate says the text check is the best available" has 'best available' "$gate"
  check "${FUNCNAME[0]} alert fix names its branch" has 'work/agent-knowledge-alert' "$fix"
  local fix_line gate_line step6_line
  fix_line="$(awk -v h='### Before step 6: ship' 'index($0, h) == 1 { print NR; exit }' "$ROLLOUT")"
  gate_line="$(awk -v h='### Before step 6: check every machine' 'index($0, h) == 1 { print NR; exit }' "$ROLLOUT")"
  step6_line="$(awk -v h='## Step 6: ' 'index($0, h) == 1 { print NR; exit }' "$ROLLOUT")"
  check "${FUNCNAME[0]} fix, then gate, then step 6" \
    test "${fix_line:-0}" -gt 0 -a "${fix_line:-0}" -lt "${gate_line:-0}" -a "${gate_line:-0}" -lt "${step6_line:-0}"
}

rollout_submits_proposal_before_step7() {
  local s gate
  s="$(section "$ROLLOUT" '### Before step 7: submit the AGENTS.md proposal')"
  check "${FUNCNAME[0]} section exists" test -n "$s"
  for want in '~/.agents/common' 'agents/cases/knowledge-project-scope.md' 'knowledge-sync' \
    "KNOWLEDGE_WRITER=agent:claude knowledge-remember propose agents-md-knowledge-skill --target agents/AGENTS.md --case agents/cases/knowledge-project-scope.md --case agents/cases/vault-writer-as-codex.md --session '<harness and id>' <docs/proposal/agents-md-knowledge-skill.md" \
    'knowledge-review list' 'rejects'; do
    check "${FUNCNAME[0]} mentions $want" has "$want" "$s"
  done
  gate="$(section "$ROLLOUT" '## Step 7: ')"
  for want in '- [ ] Step 2 passes on all four machines' '- [ ] The `using-knowledge` skill loads in Claude, in Codex and in Grok' \
    '- [ ] Both cases are re-run live'; do
    check "${FUNCNAME[0]} step 7 gate: $want" has "$want" "$gate"
  done
  local p="$ROOT/docs/proposal/agents-md-knowledge-skill.md" results risk c
  results="$(section "$p" '## Case results' | tr '\n' ' ' | tr -s ' ')"
  for c in agents/cases/knowledge-project-scope.md agents/cases/vault-writer-as-codex.md; do
    check "${FUNCNAME[0]} proposal: $c to be re-run live" \
      has_re "${c//./\\.}( \\(new\\))?: to be re-run live before approval" "$results"
  done
  check "${FUNCNAME[0]} proposal: both cases marked to be re-run" \
    test "$(grep -o 'to be re-run live before approval' <<<"$results" | wc -l)" -eq 2
  risk="$(section "$p" '## Risk' | tr '\n' ' ' | tr -s ' ')"
  check "${FUNCNAME[0]} proposal risk states the step 2 gate" has 'Step 2 of the agent-knowledge rollout passes on all four machines' "$risk"
  check "${FUNCNAME[0]} proposal risk states the Grok choice" has 'Grok cannot load it' "$risk"
  check "${FUNCNAME[0]} proposal risk states the live re-run" has 'Both cases below are re-run live' "$risk"
  check "${FUNCNAME[0]} proposal file is in the repo" test -f "$p"
  check "${FUNCNAME[0]} case file is in the repo" test -f "$ROOT/docs/proposal/knowledge-project-scope.md"
}

# line_of FILE-TEXT PATTERN -> the first line number whose text contains PATTERN, or 0
line_of() { awk -v k="$2" 'index($0, k) { print NR; exit }' <<<"$1" | grep . || echo 0; }

rollout_proposal_sequence_and_gates() {
  local s sub step7 step8 p="$ROOT/docs/proposal/agents-md-knowledge-skill.md" risk
  s="$(section "$ROLLOUT" '### Before step 7: submit the AGENTS.md proposal')"
  local tag results grep_line propose
  tag="$(line_of "$s" 'retag docgraph-native-install-0-11-2-2026-11-08 docgraph-mcp')"
  results="$(line_of "$s" 'then write the results into the proposal')"
  grep_line="$(line_of "$s" "! grep -q 'to be re-run' docs/proposal/agents-md-knowledge-skill.md &&")"
  propose="$(line_of "$s" 'KNOWLEDGE_WRITER=agent:claude knowledge-remember propose')"
  check "${FUNCNAME[0]} order: tag the case's fact, re-run, check, propose" \
    test "$tag" -gt 0 -a "$tag" -lt "$results" -a "$results" -lt "$grep_line" -a "$grep_line" -lt "$propose"
  check "${FUNCNAME[0]} the case runs in a git repo, docgraph-mcp" has '/mnt/work/projects/docgraph-mcp' "$s"
  check "${FUNCNAME[0]} no pdomain-data in the submit sequence" not has 'pdomain-data' "$s"
  step7="$(section "$ROLLOUT" '## Step 7: ')"
  check "${FUNCNAME[0]} step 7 gate: step 5 on all four machines, every agent" \
    has 'Step 5 passes on all four machines, for every agent installed there' "$step7"
  risk="$(section "$p" '## Risk' | tr '\n' ' ' | tr -s ' ')"
  check "${FUNCNAME[0]} proposal risk: step 5 on all four machines, every agent" \
    has 'Step 5 passes on all four machines, for every agent installed there' "$risk"
  check "${FUNCNAME[0]} proposal failure says the session was not recorded" \
    has 'was not' "$(section "$p" '## Failure' | tr '\n' ' ' | tr -s ' ')"
  check "${FUNCNAME[0]} case file uses docgraph-mcp" grep -q 'docgraph-native-install-0-11-2-2026-11-08' "$ROOT/docs/proposal/knowledge-project-scope.md"
  check "${FUNCNAME[0]} case file no longer names pdomain-data" lacks 'pdomain-data' "$ROOT/docs/proposal/knowledge-project-scope.md"
  step8="$(section "$ROLLOUT" '## Step 8: ')"
  check "${FUNCNAME[0]} step 8 check names the project" has 'knowledge-remember search --project pdomain-data pgdp corpus' "$step8"
  check "${FUNCNAME[0]} step 8 index check names the project" has 'knowledge-remember index --project pdomain-data' "$step8"
  sub="$(section "$ROLLOUT" '### Before step 3: ')"
  check "${FUNCNAME[0]} step 3 preflight builds the plan unprivileged" has 'install-server.sh --root "$plan" --no-account' "$sub"
  check "${FUNCNAME[0]} step 3 preflight diffs authorized_keys and server.conf" \
    has 'diff "$plan/var/lib/knowledge-git/.ssh/authorized_keys"' "$sub"
  check "${FUNCNAME[0]} step 3 preflight stops on a difference" has 'stops the rollout until the owner decides' "$sub"
  sub="$(section "$ROLLOUT" '### Before step 6: check every machine')"
  check "${FUNCNAME[0]} step 6 gate loops over the four links" has 'for c in knowledge-sync knowledge-remember knowledge-review knowledge-mcp; do' "$sub"
  check "${FUNCNAME[0]} step 6 gate checks the semantic unit" has 'systemctl --user cat knowledge-semantic.service' "$sub"
  check "${FUNCNAME[0]} step 6 gate prints a pass" has 'step 6 check: pass' "$sub"
  sub="$(section "$ROLLOUT" '## Step 6: ')"
  check "${FUNCNAME[0]} step 6 commit has a message" has "git commit -m '" "$sub"
  check "${FUNCNAME[0]} step 6 first-release rollback" has_re 'no previous release' "$sub"
  check "${FUNCNAME[0]} step 6 lists the common repo's old plan note" \
    has 'docs/superpowers/plans/2026-10-29-cross-machine-consistency.md' "$sub"
  sub="$(section "$ROLLOUT" '### Before step 7: submit the AGENTS.md proposal')"
  check "${FUNCNAME[0]} Codex hook check sits after the retag, before the results" \
    test "$(line_of "$sub" 'Tag just the case')" -lt "$(line_of "$sub" 'CLAUDE_PLUGIN_ROOT')" -a \
    "$(line_of "$sub" 'CLAUDE_PLUGIN_ROOT')" -lt "$(line_of "$sub" 'Write both results')"
  check "${FUNCNAME[0]} other machines see the tag after their next sync" has 'after their next sync' "$sub"
  check "${FUNCNAME[0]} step 5 no longer holds the Codex hook check" lacks 'CLAUDE_PLUGIN_ROOT' <(section "$ROLLOUT" '## Step 5: ')
  sub="$(section "$ROLLOUT" '### Before step 3: ')"
  check "${FUNCNAME[0]} pkexec comparison first, rm -rf last" \
    test "$(line_of "$sub" 'pkexec-queued cat "$live"')" -lt "$(line_of "$sub" 'rm -rf "$plan"')"
  sub="$(section "$ROLLOUT" '### Before step 6: check every machine')"
  check "${FUNCNAME[0]} semantic unit text is saved before grep" has 'unit="$(systemctl --user cat knowledge-semantic.service)"' "$sub"
  sub="$(section "$ROLLOUT" '## Step 2: ')"
  check "${FUNCNAME[0]} step 2 says Codex approves the changed hook" has 'Codex asks to approve the changed hook once' "$sub"
}

rollout_maps_folders_to_steps() {
  local s
  s="$(section "$ROLLOUT" '### Later releases')"
  check "${FUNCNAME[0]} section exists" test -n "$s"
  check "${FUNCNAME[0]} knowledge-server" has_re '^\| `knowledge-server/` \| Step 3' "$s"
  check "${FUNCNAME[0]} knowledge-server lib change adds step 2" has_re '^\| `knowledge-server/` .*step 2 if `knowledge-server/lib/` changed' "$s"
  check "${FUNCNAME[0]} knowledge-semantic" has_re '^\| `knowledge-semantic/` \| Step 4' "$s"
  check "${FUNCNAME[0]} knowledge-sync" has_re '^\| `knowledge-sync/` \| Step 2' "$s"
  check "${FUNCNAME[0]} knowledge-mcp" has_re '^\| `knowledge-mcp/` \| Step 2' "$s"
  check "${FUNCNAME[0]} plugin" has_re '^\| `plugin/` or anything the plugin bundles \| Step 5' "$s"
  check "${FUNCNAME[0]} client change rebuilds the plugin" has 'always include rebuilding the plugin' "$s"
}

semantic_readme_cli_sends_no_project() {
  local r="$ROOT/knowledge-semantic/README.md"
  # shellcheck disable=SC2016 # backticks are literal Markdown in the expected text
  check "${FUNCNAME[0]} says the CLI never sends project" grep -qF 'never sends `project`' "$r"
  check "${FUNCNAME[0]} sync README says the boost follows the merge" \
    grep -qF 'never sends the' "$README"
}

sync_readme_covers_operations
sync_readme_names_this_repo
sync_readme_projects_explains_default
rollout_step2_backs_up_and_undoes_in_order
rollout_step6_rebases_and_checks
rollout_gates_before_step6
rollout_submits_proposal_before_step7
rollout_proposal_sequence_and_gates
rollout_maps_folders_to_steps
semantic_readme_cli_sends_no_project
rollout_lists_steps

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
