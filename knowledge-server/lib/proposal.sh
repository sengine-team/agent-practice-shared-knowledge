#!/usr/bin/env bash
# How an inbox proposal is read. Sourced by knowledge-review, which writes approval and rejection
# commits, and by the pre-receive hook, which checks an approver key's commits against them, so the
# two read a proposal the same way.

# proposal_fm FILE KEY -> the frontmatter value of KEY
proposal_fm() {
  awk -v k="$2" '
    NR == 1 && $0 == "---" { inside = 1; next }
    inside && $0 == "---" { exit }
    inside && index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }
  ' "$1"
}

# proposal_section FILE HEADING -> the section's lines, outer blank lines trimmed
proposal_section() {
  awk -v h="## $2" '
    $0 == h { on = 1; next }
    on && /^## / { exit }
    on { line[++n] = $0 }
    END {
      first = 1; while (first <= n && line[first] !~ /[^ \t]/) first++
      last = n; while (last >= first && line[last] !~ /[^ \t]/) last--
      for (i = first; i <= last; i++) print line[i]
    }
  ' "$1"
}

# proposal_diff FILE -> the diff inside the ```diff block of ## Change
proposal_diff() {
  awk '
    $0 == "## Change" { on = 1; next }
    on && /^## / { exit }
    on && /^```diff/ { inblock = 1; next }
    on && inblock && /^```/ { exit }
    on && inblock { print }
  ' "$1"
}

# proposal_target_allowed TARGET -> 0 if a proposal may change TARGET
proposal_target_allowed() {
  local name='[a-z0-9][a-z0-9._-]*\.md'
  [[ "$1" == agents/AGENTS.md || "$1" == agents/projects/README.md ]] && return 0
  [[ "$1" =~ ^(agents/machines|agents/projects|knowledge/decisions)/$name$ ]] && return 0
  [[ "$1" =~ ^skill:[^:]+:[^:]+$ ]] && return 0
  return 1
}

# proposal_hunks_match DIFF -> 0 if each hunk's body has exactly the old and new line counts its
# @@ header gives. An empty line counts as context, as git apply treats it.
proposal_hunks_match() {
  awk '
    function header(line,   m, o, n) {
      if (!match(line, /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/)) return 0
      split(substr(line, 4), m, " ")
      o = m[1]; n = m[2]
      sub(/^-/, "", o); sub(/^\+/, "", n)
      want_old = (o ~ /,/) ? substr(o, index(o, ",") + 1) + 0 : 1
      want_new = (n ~ /,/) ? substr(n, index(n, ",") + 1) + 0 : 1
      return 1
    }
    BEGIN { in_hunk = 0; bad = 0 }
    in_hunk && (old < want_old || new < want_new) {
      c = substr($0, 1, 1)
      if ($0 == "" || c == " ") { old++; new++ }
      else if (c == "-") old++
      else if (c == "+") new++
      else if (c == "\\") { }
      else { bad = 1; exit }
      if (old > want_old || new > want_new) { bad = 1; exit }
      next
    }
    in_hunk {
      in_hunk = 0
      if (substr($0, 1, 1) == "\\") next
      if ($0 ~ /^(@@ |--- |diff )/) { }
      else if ($0 == "" || $0 ~ /^[ +-]/) { bad = 1; exit }
    }
    /^@@ / { if (!header($0)) { bad = 1; exit } in_hunk = 1; old = 0; new = 0; hunks++ }
    END { if (bad || (in_hunk && (old < want_old || new < want_new))) exit 1; exit 0 }
  ' "$1"
}

# proposal_diff_problem DIFF TARGET -> prints why DIFF may not be applied for TARGET and returns 1, or 2 if it cannot tell;
# returns 0 if DIFF changes only TARGET, with no rename, copy or binary section. Uses the git
# repository in the current directory to read the paths, with the same -p1 the apply uses.
proposal_diff_problem() {
  local diff="$1" target="$2" bad="" path n=0 rc=0 status=0 list="$1.paths"
  : >"$list" || { printf 'cannot read the paths the diff touches\n'; return 2; }
  git apply --numstat -z -p1 "$diff" >"$list" 2>/dev/null || status=$?
  while IFS= read -r -d '' path; do
    path="${path#*$'\t'*$'\t'}"
    n=$((n + 1))
    [ "$path" = "$target" ] || bad="$path"
  done <"$list"
  rm -f "$list"
  # git prints every path or none, so a failure after some paths means the list may be short.
  [ "$status" -eq 0 ] || [ "$n" -eq 0 ] || { printf 'cannot read the paths the diff touches\n'; return 2; }
  grep -Eq '^(rename|copy) (from|to) |^GIT binary patch|^Binary files ' "$diff" || rc=$?
  [ "$rc" -le 1 ] || { printf 'cannot check the diff\n'; return 2; }
  [ "$rc" = 1 ] || bad="rename, copy or binary section"
  if [ "$n" -eq 0 ] && [ -z "$bad" ]; then
    bad="no file"
  fi
  # git apply trusts a hunk header's line counts, so a header that promises fewer lines than the
  # hunk holds drops the rest without an error. Every hunk must hold exactly what it says.
  if [ -z "$bad" ] && ! proposal_hunks_match "$diff"; then
    printf 'diff has a hunk whose line counts do not match its header\n'
    return 1
  fi
  if [ -n "$bad" ]; then
    printf 'diff touches %s, not the target %s\n' "$bad" "$target"
    return 1
  fi
}
