# shellcheck shell=bash disable=SC2016 # the awk programs are single-quoted
# Remember what became of each approval, so that every outcome is alerted and none is retried in vain.
# knowledge-auto-approve sets the files, remote_ref and approved, and supplies knowledge_alert.

# A record is "<id> <commit before it> <target> [<epoch>]". Any "Approve <id>" after that commit is
# alerted. The epoch, when our review ended, only picks the words: clocks step and rebases redate.
edit_pending() { # edit_pending AWK_ARGS...: rewrite the record file through one awk program
  awk "$@" "$pending_file" >"$pending_file.new" && mv -f "$pending_file.new" "$pending_file"
}
close_pending() { # close_pending ID [EPOCH]: an empty EPOCH reopens the record before another attempt
  edit_pending -v id="$1" -v at="${2-$(date +%s)}" '$1 == id { $0 = $1 " " $2 " " $3 (at == "" ? "" : " " at) } { print }'
}
forget_pending() { edit_pending -v id="$1" '$1 != id'; }

landed() { # landed ID: alert each "Approve ID" commit on the remote, oldest first, moving the record
  # past each one delivered. Status 0: one was found. 1: none, or one is unpushed. 2: Git failed.
  local id="$1" base target until log sha at how files unpushed left=""
  read -r base target until < <(awk -v id="$id" '$1 == id { print $2, $3, $4 }' "$pending_file") || return 1
  log="$(git log --reverse --topo-order --format='%h %ct %s' "$base..$remote_ref")" || return 2
  log="$(awk -v s="Approve $id" '{ h = $1; t = $2; sub(/^[^ ]+ [^ ]+ /, "") } $0 == s { print h, t }' <<<"$log")"
  [ -n "$log" ] || return 1
  while read -r sha at <&3; do
    files="$(git diff-tree -r --no-commit-id --name-only "$sha" -- . ':(exclude)knowledge/inbox')" || return 2
    [ "${#files}" -le 2000 ] || files="${files:0:2000} and more" # an over-long argument is never delivered
    how="Auto-approved"
    [ -z "$until" ] || [ "$at" -le "$until" ] || how="Approved, by hand or automatically"
    printf 'knowledge-auto-approve: approved %s (%s) as %s\n' "$id" "$target" "$sha"
    approved=$((approved + 1))
    knowledge_alert "knowledge:auto-approved:$id:$sha" "$how: $id" \
      "Changed ${files//$'\n'/ } in commit $sha. To undo it, in an owner clone: git revert $sha, then push with an owner key." ||
      { left=1 && break; }
    edit_pending -v id="$id" -v sha="$sha" '$1 == id { $2 = sha } { print }'
  done 3<<<"$log"
  unpushed="$(git log --format=%s "$remote_ref..HEAD")" || return 2
  ! grep -qxF "Approve $id" <<<"$unpushed" || return 1
  [ -n "$left" ] || forget_pending "$id"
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
