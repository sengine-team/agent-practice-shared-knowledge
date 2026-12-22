# shellcheck shell=bash
# Deterministic git-diff and section scaffolding for `knowledge-remember propose --from-file`.

propose_resolve_path() { # PATH -> absolute path resolved against caller_dir
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "$caller_dir" "$1" ;;
  esac
}

propose_generate_diff() { # TARGET FROM_FILE -> deterministic unified diff for TARGET
  local target="$1" from_file="$2" resolved base old_hdr raw rc=0
  [[ "$target" != skill:* ]] || die 2 "--from-file cannot be used with skill: targets"
  resolved="$(propose_resolve_path "$from_file")"
  [ -f "$resolved" ] && [ -r "$resolved" ] || die 2 "--from-file is missing or unreadable: $from_file"
  if [ -f "$target" ]; then
    base="$target"
    old_hdr="--- a/$target"
  else
    base="/dev/null"
    old_hdr="--- /dev/null"
  fi
  raw="$(git diff --no-index --no-ext-diff --no-color --no-renames --unified=3 -- "$base" "$resolved" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    die 2 "no changes between $target and $from_file"
  elif [ "$rc" -ne 1 ]; then
    die 1 "git diff failed for $from_file"
  fi
  if grep -Eq '^(GIT binary patch|Binary files )' <<<"$raw"; then
    die 2 "binary diff between $target and $from_file is not allowed"
  fi
  awk -v oh="$old_hdr" -v nh="+++ b/$target" '
    !body && /^@@ / { print oh; print nh; body = 1 }
    body { print }
    END { if (!body) exit 1 }
  ' <<<"$raw" || die 2 "could not produce unified diff hunks for $target"
}

propose_read_optional_stdin() { # prints trimmed stdin when piped, empty when stdin is a tty or empty
  [ ! -t 0 ] || return 0
  local body
  body="$(cat)"
  printf '%s\n' "$body" | sed -e '/[^[:space:]]/,$!d'
}

propose_append_section() { # HEADING FLAG_KEY DEFAULT_TEXT SCAFFOLD CURRENT_BODY
  local heading="$1" flag="$2" fallback="$3" scaffold="$4" current="$5" val=""
  if grep -qx "## $heading" <<<"$current"; then
    return 0
  fi
  val="${write_options[$flag]-}"
  if [ -n "$val" ]; then
    printf '\n## %s\n%s\n' "$heading" "$val"
  elif [ "$scaffold" -eq 1 ]; then
    printf '\n## %s\n%s\n' "$heading" "$fallback"
  fi
}

propose_default_case_results() {
  if [ "${#write_cases[@]}" -eq 0 ]; then
    printf 'TODO: record re-run case results\n'
    return 0
  fi
  local c
  for c in "${write_cases[@]}"; do
    printf -- '- %s: TODO: record re-run result\n' "$c"
  done
}

propose_assemble_body() { # TARGET SCAFFOLD -> prints assembled proposal sections
  local target="$1" scaffold="$2" from_file="${write_options["--from-file"]-}"
  local stdin_body="" out="" diff_text=""
  stdin_body="$(propose_read_optional_stdin)"
  if [ -n "$from_file" ]; then
    if grep -qx '## Change' <<<"$stdin_body"; then
      die 2 "cannot combine --from-file with a ## Change section on stdin"
    fi
    diff_text="$(propose_generate_diff "$target" "$from_file")"
    out="$(printf '## Change\n\140\140\140diff\n%s\n\140\140\140\n' "$diff_text")"
    if [ -n "$stdin_body" ]; then
      out+=$'\n'"$stdin_body"$'\n'
    fi
  elif [ "$scaffold" -eq 1 ] && [[ "$target" == skill:* ]]; then
    out=$'## Change\nDescribe the skill change.\n\n## Decision\nTODO: state the approved decision.\n'
    if [ -n "$stdin_body" ]; then out="$stdin_body"$'\n'; fi
  elif [ "$scaffold" -eq 1 ]; then
    die 2 "--scaffold requires --from-file FILE (unless target is skill:...)"
  else
    out="$stdin_body"
  fi
  out+="$(propose_append_section Failure --failure 'TODO: describe the observed failure.' "$scaffold" "$out")"
  out+="$(propose_append_section Cause --cause 'TODO: describe the root cause.' "$scaffold" "$out")"
  out+="$(propose_append_section Risk --risk 'TODO: describe the risk of this change.' "$scaffold" "$out")"
  out+="$(propose_append_section 'Case results' --case-results "$(propose_default_case_results)" "$scaffold" "$out")"
  printf '%s\n' "$out" | sed -e '/[^[:space:]]/,$!d'
}

propose_has_scaffold_opts() {
  local opt
  for opt in --from-file --scaffold --failure --cause --risk --case-results; do
    if [[ -v "write_options[$opt]" ]]; then return 0; fi
  done
  return 1
}
