# shellcheck shell=bash
# Remember what became of each approval, so that every outcome is alerted and none is retried in vain.
# knowledge-auto-approve sets the files, remote_ref and approved, and supplies knowledge_alert.

# A record is "<id> <commit before it> <target> [<epoch>]". Any "Approve <id>" after that commit is
# alerted. The epoch, when our review ended, only picks the words: clocks step and rebases redate.
close_pending() { # close_pending ID [EPOCH]: an empty EPOCH reopens the record before another attempt
  awk -v id="$1" -v at="${2-$(date +%s)}" '$1 == id { $0 = $1 " " $2 " " $3 (at == "" ? "" : " " at) } { print }' "$pending_file" >"$pending_file.new"
  mv -f "$pending_file.new" "$pending_file"
}

forget_pending() {
  awk -v id="$1" '$1 != id' "$pending_file" >"$pending_file.new"
  mv -f "$pending_file.new" "$pending_file"
}

landed() { # landed ID: true when its pending approval is on the remote branch; alerts, and forgets
  # it once the alert is delivered
  local id="$1" base target until sha how
  read -r base target until < <(awk -v id="$id" '$1 == id { print $2, $3, $4 }' "$pending_file") || return 1
  read -r sha how < <(git log --format='%h %ct %s' "$base..$remote_ref" | awk -v s="Approve $id" -v u="$until" '
    { h = $1; t = $2; sub(/^[^ ]+ [^ ]+ /, "") }
    $0 == s { print h, (u == "" || t <= u + 0 ? "Auto-approved" : "Approved, by hand or automatically"); exit }')
  [ -n "$sha" ] || return 1
  printf 'knowledge-auto-approve: approved %s (%s) as %s\n' "$id" "$target" "$sha"
  knowledge_alert "knowledge:auto-approved:$id" "$how: $id" \
    "Changed $target in commit $sha. To undo it, in an owner clone: git revert $sha, then push with an owner key." && forget_pending "$id"
  approved=$((approved + 1))
}

transient() { # transient RC OUTPUT: true when a later run may succeed with nothing changed
  # From 128 on, a signal ended it or Git could not work, for example beside a stale index.lock.
  [ "$1" -lt 128 ] || return 0
  # Only knowledge-review's own last lines, never the proposal text it printed before them.
  tail -n 2 <<<"$2" | grep -qE '^knowledge-review: (another knowledge-sync or knowledge-review is running|could not lock|knowledge-sync could not complete|push failed|local commits remain outside|the checkout changed during|the working tree changed during|the review is not based directly on|configure the Git author|could not commit the review|could not restore the review files|cannot read the staged review)'
}

may_have_pushed() { # may_have_pushed RC OUTPUT
  [ "$1" -ge 128 ] || tail -n 2 <<<"$2" | grep -qE '^knowledge-review: .*(push failed|local commits were kept|commit is still local)'
}

transient_count() { # transient_count ID [NEW]: print the count, or set it to NEW (0 removes it)
  [ "$#" -eq 2 ] || { awk -v id="$1" '$1 == id { n = $2 } END { print n + 0 }' "$transient_file" && return; }
  awk -v id="$1" '$1 != id' "$transient_file" >"$transient_file.new"
  [ "$2" -eq 0 ] || printf '%s %s\n' "$1" "$2" >>"$transient_file.new"
  mv -f "$transient_file.new" "$transient_file"
}

reason() { # reason RC: the last lines on stdin that say something, or the exit code
  grep -E '[^[:space:]]' | tail -n 3 | tr '\n' ' ' || printf 'It ended with exit %s and no message. ' "$1"
}

refused() { # refused KEY: true while a refusal stands
  awk -v key="$1" -v now="$(date +%s)" '
    $0 == key || (index($0, key " retry ") == 1 && $NF > now) { found = 1 }
    END { exit !found }' "$failed_file"
}

refuse() { # refuse KEY ID RC OUTPUT: alert, then record it, so an undelivered alert is tried again
  printf 'knowledge-auto-approve: could not approve %s (exit %s): %s\n' "$2" "$3" "$4" >&2
  knowledge_alert "knowledge:auto-approve-failed:$2" "Could not auto-approve $2" \
    "$(reason "$3" <<<"$4")It stays in knowledge/inbox; run knowledge-review approve or reject." || return 0
  awk -v key="${1%% retry *} retry " 'index($0, key) != 1' "$failed_file" >"$failed_file.new"
  printf '%s\n' "$1" >>"$failed_file.new"
  mv -f "$failed_file.new" "$failed_file"
}
