# shellcheck shell=bash
# Proposal validation and committing named cases without taking unrelated staging.

# shellcheck source=knowledge-server/lib/proposal.sh
. "$(find_lib proposal.sh)"
# shellcheck source=knowledge-triage/lib/propose-scaffold.sh
. "$(find_lib propose-scaffold.sh)"

check_proposal_body() {
  local target="$1" body="$2" heading
  for heading in Change Failure Cause Risk 'Case results'; do
    grep -qx "## $heading" <<<"$body" || die 1 "the proposal needs a ## $heading section"
  done
  if [[ "$target" == skill:* ]] && ! grep -qx '## Decision' <<<"$body"; then die 1 "a skill: proposal needs a ## Decision section"; fi
}

resolved_case() { # resolved_case PATH -> 0 when PATH is the file itself, not a symlink
  local path="$1" resolved dir
  if command -v readlink >/dev/null 2>&1 && readlink -f -- / >/dev/null 2>&1; then
    resolved="$(readlink -f -- "$path")"
  else
    dir="$(
      unset CDPATH
      cd -- "$(dirname -- "$path")" && pwd -P
    )" || return 1
    resolved="$dir/$(basename -- "$path")"
    [ ! -L "$path" ] || return 1
  fi
  [ "$resolved" = "$(pwd -P)/$path" ]
}

check_proposal_cases() {
  local path
  for path in "$@"; do
    [[ "$path" =~ ^agents/cases/[A-Za-z0-9][A-Za-z0-9._-]*\.md$ ]] || die 2 "case $path must be a file under agents/cases/"
    [ -f "$path" ] || die 1 "case $path does not exist; add it under agents/cases/ first"
    resolved_case "$path" || die 2 "case $path must not use symlinks"
    if git cat-file -e "HEAD:$path" 2>/dev/null; then
      git diff --quiet HEAD -- "$path" || die 2 "case $path has changes; agents may only add cases"
    fi
    refuse_secrets "$path" "$path"
  done
}

check_proposal_change() {
  local file="$1" target="$2" reason
  if [[ "$target" == skill:* ]]; then
    [ -n "$(proposal_section "$file" Decision)" ] || die 2 'a skill: proposal needs text under ## Decision'
    return
  fi
  # Require a closed fence; proposal_diff reads the same block during approval.
  proposal_section "$file" Change | awk '
    /^```diff$/ { opened = 1; next }
    opened && /^```$/ { closed = 1; exit }
    END { exit !closed }
  ' || die 2 '## Change needs a closed fenced diff block'
  proposal_diff "$file" >"$file.diff"
  reason="$(proposal_diff_problem "$file.diff" "$target")" || die 2 "$reason"
  if ! git apply --check -p1 "$file.diff" 2>/dev/null; then
    die 2 "## Change diff does not apply to $target; refresh it against the current repo"
  fi
  if ! git diff --quiet HEAD -- "$target"; then
    die 2 "target $target has uncommitted changes; commit or remove them first"
  fi
}

commit_proposal() { # commit_proposal PATH MESSAGE TMPFILE [CASE...]: preserve unrelated staging
  local path="$1" msg="$2" tmp="$3" index case_path
  shift 3
  local changes
  changes="$(git status --porcelain -- "$path")"
  [ -z "$changes" ] || die 1 "$path has uncommitted changes"
  index="$(mktemp "$(git rev-parse --git-dir)/knowledge-proposal-index.XXXXXX")"
  # An isolated index keeps both unrelated staging and caller-staged cases intact on failure.
  if ! GIT_INDEX_FILE="$index" git read-tree HEAD; then
    rm -f "$index"
    die 1 "cannot prepare the proposal commit"
  fi
  if ! publish_write_file "$tmp" "$path"; then
    rm -f -- "$index"
    die 1 "cannot write $path"
  fi
  if ! GIT_INDEX_FILE="$index" git add -- "$path" "$@"; then
    rm -f "$index" "$path"
    die 1 "git add failed for $path; cases and staging are unchanged"
  fi
  for case_path in "$@"; do
    if [[ "$(GIT_INDEX_FILE="$index" git ls-files --stage -- "$case_path")" != '100644 '* ]]; then
      rm -f "$index" "$path"
      die 2 "case $case_path must have Git mode 100644"
    fi
  done
  if ! GIT_INDEX_FILE="$index" ak_git_configured commit -q -m "$msg"; then
    rm -f "$index" "$path"
    die 1 "git commit failed for $path; cases and staging are unchanged"
  fi
  rm -f "$index"
  git reset -q -- "$path" "$@"
  printf '%s\n' "$path"
}

cmd_propose() {
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember propose SLUG --target TARGET [--case PATH]... <SECTIONS>"
  local slug="$1" onboarding=false id body path tmp w
  shift
  parse_write_options propose "$@"
  require_slug "$slug"

  local target="${write_options["--target"]-}"
  proposal_target_allowed "$target" || die 2 "target must be agents/AGENTS.md, agents/machines/<host>.md, agents/projects/<file>.md, knowledge/decisions/<slug>.md or skill:<repo-path>:<file>"
  if [[ -v 'write_options[--scaffold]' ]]; then
    propose_assemble_body "$target" 1
    return 0
  fi
  if [[ -v 'write_options[--onboarding]' ]]; then onboarding=true; fi
  if [ "${#write_cases[@]}" -eq 0 ] && [ "$onboarding" = false ]; then die 2 "name at least one --case agents/cases/<slug>.md, or pass --onboarding"; fi
  w="$(writer "${write_options["--writer"]-}")"
  if propose_has_scaffold_opts; then body="$(propose_assemble_body "$target" 0)"; else body="$(read_body)"; fi
  check_proposal_body "$target" "$body"
  id="$(date +%Y%m%d)-$host-$slug"
  path="knowledge/inbox/$id.md"

  begin_write
  check_proposal_cases "${write_cases[@]}"
  [[ ! -e $path && ! -L $path ]] || die 1 "$path already exists"
  [[ ! -L knowledge/inbox ]] || die 1 'knowledge/inbox must be a local directory'
  mkdir -p -- knowledge/inbox
  tmp="$(mktemp "knowledge/inbox/.knowledge-remember.XXXXXX")"
  trap 'rm -f -- "$tmp" "$tmp.diff" "$tmp.diff.paths"' EXIT
  {
    printf -- '---\nkind: proposal\nid: %s\ntarget: %s\nmachine: %s\ndate: %s\n' "$id" "$target" "$host" "$today"
    printf 'session: %s\nwriter: %s\nonboarding: %s\n' "$(one_line "${write_options["--session"]-unrecorded}")" "$w" "$onboarding"
    printf 'cases: [%s]\n' "$(
      IFS=,
      printf '%s' "${write_cases[*]}" | sed 's/,/, /g'
    )"
    printf -- '---\n%s\n' "$body"
  } >"$tmp"
  check_proposal_change "$tmp" "$target"
  refuse_secrets "$tmp" "$path"
  commit_proposal "$path" "Proposal: $id" "$tmp" "${write_cases[@]}"
  rm -f -- "$tmp.diff"
  trap - EXIT
  maybe_sync "${write_options["--no-sync"]-0}"
}
