# shellcheck shell=bash
# Policy checks for knowledge-server/hooks/pre-receive.

check_identity() { # commit
  local c="$1" emails ae ce
  emails="$(git log -1 --format='%ae%n%ce%nx' "$c")"
  ae="${emails%%$'\n'*}" ce="${emails#*$'\n'}" ce="${ce%$'\n'x}"
  [ "$ae" = "$identity" ] || reject "commit ${c:0:12} has an unauthorized author email for $role"
  [ "$ce" = "$identity" ] || reject "commit ${c:0:12} has an unauthorized committer email for $role"
}

check_agent_commit() { # commit
  local msg rc=0
  msg="$(agent_commit_violation "$1")" || rc=$?
  [ "$rc" != 2 ] || broken "$msg"
  [ "$rc" = 0 ] || reject "${msg:-commit ${1:0:12} is not allowed}"
}

changed_files() { # commit -> caches NUL-delimited changes at $tmp/changes.COMMIT
  [[ " ${_CHANGED_CACHED-} " == *" $1 "* ]] && return 0
  git diff-tree --root -r -z --no-commit-id --raw --no-abbrev --no-renames --diff-filter=d --diff-merges=first-parent "$1" >"$tmp/changes.$1" || broken "cannot list the files commit ${1:0:12} changes"
  _CHANGED_CACHED="${_CHANGED_CACHED-} $1"
}

check_facts() { # newrev commit
  local new="$1" c="$2" head p entry type oid msg rc
  changed_files "$c"
  while IFS= read -r -d '' head && IFS= read -r -d '' p; do
    # Only knowledge/facts/*.md are facts; agent_path_allowed blocks other agent files there.
    case "$p" in knowledge/facts/*.md) ;; *) continue ;; esac
    entry="$(git --literal-pathspecs ls-tree "$new" -- "$p")" || broken "cannot read $p to check it"
    [ -n "$entry" ] || continue # no longer there at the new tip
    read -r _ type oid _ <<<"$entry"
    # A submodule entry whose commit is not in this repo has nothing to read.
    [ "$type" != commit ] || git cat-file -e "$oid" || continue
    git show "$oid" >"$tmp/fact" || broken "cannot read $p to check it"
    rc=0
    msg="$(fact_check "$tmp/fact")" || rc=$?
    [ "$rc" != 1 ] || reject "invalid fact $p: $msg"
    [ "$rc" = 0 ] || broken "cannot check fact $p"
    rm -f "$tmp/fact"
  done <"$tmp/changes.$c"
}

check_secrets() { # commit: refuse a credential in any file the commit adds or changes
  local c="$1" head p mode oid msg rc
  if secret_check_locale; then :; fi
  changed_files "$c"
  while IFS= read -r -d '' head && IFS= read -r -d '' p; do
    read -r _ mode _ oid _ <<<"$head"
    [ "$mode" != 160000 ] || continue # a submodule entry has no file here
    git cat-file blob "$oid" >"$tmp/secret" || broken "cannot read $p to scan it"
    rc=0
    msg="$(secret_scan "$tmp/secret" "$p")" || rc=$?
    rm -f "$tmp/secret"
    [ "$rc" != 1 ] || reject "commit ${c:0:12}: $msg. Remove it and push again"
    [ "$rc" = 0 ] || broken "commit ${c:0:12}: $msg"
  done <"$tmp/changes.$c"
}

stage_approver_skill_decision() { # commit parent id prop target index
  local c="$1" parent="$2" id="$3" prop="$4" target="$5" index="$6" dec entry blob body decision
  dec="knowledge/decisions/$id.md"
  entry="$(git ls-tree "$parent" -- "$dec")" || broken "cannot check whether $dec exists"
  [ -z "$entry" ] || reject "$dec already exists"
  blob="$(git rev-parse -q --verify "$c:$dec")" || reject "approval of $id does not add $dec"
  git cat-file blob "$blob" >"$tmp/decision.$id"
  [ "$(proposal_fm "$tmp/decision.$id" id)" = "$id" ] &&
    [ "$(proposal_fm "$tmp/decision.$id" target)" = "$target" ] ||
    reject "$dec does not carry the proposal's id and target"
  body="$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm { if ($0 == "---") fm = 0; next } { print }' "$tmp/decision.$id")"
  decision="$(proposal_section "$prop" Decision)" || broken "cannot read the ## Decision of $id"
  [ "$body" = "$decision" ] || reject "$dec is not the proposal's ## Decision text"
  GIT_INDEX_FILE="$index" git update-index --add --cacheinfo "100644,$blob,$dec"
}

stage_approver_diff() { # commit id prop target index
  local c="$1" id="$2" prop="$3" target="$4" index="$5" d problem rc=0
  d="$tmp/diff.$id"
  proposal_diff "$prop" >"$d"
  [ -s "$d" ] || reject "proposal $id has no diff"
  problem="$(proposal_diff_problem "$d" "$target")" || rc=$?
  [ "$rc" != 2 ] || broken "proposal $id: $problem"
  [ "$rc" = 0 ] || reject "proposal $id: $problem"
  GIT_INDEX_FILE="$index" git apply --cached -p1 "$d" 2>/dev/null ||
    reject "proposal $id's diff does not apply to the parent of ${c:0:12}"
}

stage_approver_rejection() { # commit parent id prop index
  local c="$1" parent="$2" id="$3" prop="$4" index="$5" path entry blob
  path="knowledge/rejected/$id.md"
  entry="$(git ls-tree "$parent" -- "$path")" || broken "cannot check whether $path exists"
  [ -z "$entry" ] || reject "$path already exists"
  blob="$(git rev-parse -q --verify "$c:$path")" || reject "rejection of $id does not add $path"
  git cat-file blob "$blob" >"$tmp/rejected.$id"
  # The rejected file is the proposal, unchanged, then a ## Rejected section with the reason.
  cat "$prop" >"$tmp/rejected-head"
  printf '\n## Rejected\n\n' >>"$tmp/rejected-head"
  head -c "$(wc -c <"$tmp/rejected-head")" "$tmp/rejected.$id" |
    cmp -s - "$tmp/rejected-head" ||
    reject "$path must start with the unchanged proposal followed by a ## Rejected section"
  GIT_INDEX_FILE="$index" git update-index --add --cacheinfo "100644,$blob,$path"
}

# check_approver_commit COMMIT: an approver key may push only commits that knowledge-review makes:
# "Approve ID" applies exactly the proposal's diff (or, for a skill: target, adds its decision
# file) and removes the proposal; "Reject ID" moves the proposal to knowledge/rejected/ with a
# reason appended. The commit's tree must equal that change rebuilt from its parent.
check_approver_commit() {
  local c="$1" parents msg kind id inbox prop target index want got
  read -r -a parents <<<"$(git rev-list --parents -n 1 "$c")"
  [ "${#parents[@]}" -eq 2 ] || reject "approver commit ${c:0:12} must have exactly one parent"
  msg="$(git log -1 --format=%s "$c")"
  case "$msg" in
    "Approve "*) kind=approve id="${msg#Approve }" ;;
    "Reject "*) kind=reject id="${msg#Reject }" ;;
    *) reject "approver commit ${c:0:12} is not an approval or a rejection" ;;
  esac
  # The hostname in a proposal ID can include uppercase letters and dots.
  [[ "$id" =~ ^[0-9]{8}-[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || reject "approver commit ${c:0:12} names a bad id"
  inbox="knowledge/inbox/$id.md"
  prop="$tmp/proposal.$id"
  git cat-file blob "${parents[1]}:$inbox" >"$prop" 2>/dev/null ||
    reject "approver commit ${c:0:12}: no proposal $id in its parent"
  [ "$(proposal_fm "$prop" id)" = "$id" ] || reject "proposal $inbox does not carry id $id"
  index="$tmp/index.$id"
  GIT_INDEX_FILE="$index" git read-tree "${parents[1]}"
  printf '0 %s\t%s\n' "$ZERO" "$inbox" | GIT_INDEX_FILE="$index" git update-index --index-info
  if [ "$kind" = approve ]; then
    target="$(proposal_fm "$prop" target)"
    proposal_target_allowed "$target" || reject "proposal $id targets $target, which no proposal may change"
    if [[ "$target" == skill:* ]]; then
      stage_approver_skill_decision "$c" "${parents[1]}" "$id" "$prop" "$target" "$index"
    else
      stage_approver_diff "$c" "$id" "$prop" "$target" "$index"
    fi
  else
    stage_approver_rejection "$c" "${parents[1]}" "$id" "$prop" "$index"
  fi
  want="$(GIT_INDEX_FILE="$index" git write-tree)"
  got="$(git rev-parse "$c^{tree}")"
  [ "$want" = "$got" ] || reject "approver commit ${c:0:12} changes more than the $kind of $id"
}
