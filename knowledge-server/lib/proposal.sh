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

# proposal_diff_problem DIFF TARGET -> prints why DIFF may not be applied for TARGET and returns 1;
# returns 0 if DIFF changes only TARGET, with no rename, copy or binary section. Uses the git
# repository in the current directory to read the paths, with the same -p1 the apply uses.
proposal_diff_problem() {
  local diff="$1" target="$2" bad="" path n=0
  while IFS= read -r -d '' path; do
    path="${path#*$'\t'*$'\t'}"
    n=$((n + 1))
    [ "$path" = "$target" ] || bad="$path"
  done < <(git apply --numstat -z -p1 "$diff" 2>/dev/null || true)
  if grep -Eq '^(rename|copy) (from|to) |^GIT binary patch|^Binary files ' "$diff"; then
    bad="rename, copy or binary section"
  fi
  if [ "$n" -eq 0 ] && [ -z "$bad" ]; then
    bad="no file"
  fi
  if [ -n "$bad" ]; then
    printf 'diff touches %s, not the target %s\n' "$bad" "$target"
    return 1
  fi
}
