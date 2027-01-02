# agent-knowledge task runner. `just` lists the recipes; `just ci` is the full gate.

set dotenv-filename := ".env.just"
set shell := ["bash", "-euo", "pipefail", "-c"]

SPRAWL := 'agent-practice-sprawl'

# List recipes
default:
    @just --list --unsorted

# Install the CLI and selected host plugins
[positional-arguments]
install *args:
    ./install.sh "$@"

# Full gate; run before every commit
ci:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _ci

# Run the same gate locally
alias check := ci

# Run the full gate inside the existing scratch directory
_ci: _test diagrams-check agent-practice-docs (sprawl "--full" "--strict") (sprawl-perf "--name" "search-index-work")

# Package the checked-in runtime and user manuals
package:
    @scripts/with-build-scratch.sh scripts/package-release

# Build the release archive
alias build := package

# Test the committed archive in a fresh, disposable home
test-release:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test-release

# Install and test the packaged archive in a disposable home
_test-release:
    bash tests/release-smoke.bash "$(scripts/package-release)"

# Lint the Bash, then run every test suite
test *args:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test {{ args }}

# Run test-mcp before the Bash tests, which use knowledge-mcp/.venv
_test *args: lint-bash test-semantic test-mcp _test-bash

# ShellCheck every Bash file, and shfmt the files written in this repo
lint-bash:
    #!/usr/bin/env bash
    set -euo pipefail
    # New test files: shfmt applies to them, so they stay out of moved_bash.
    new_tests=(tests/test-knowledge-plugin.bash tests/test-knowledge-docs.bash
      tests/test-knowledge-semantic-install.bash tests/test-knowledge-project-names.bash
      tests/test-knowledge-config.bash tests/test-knowledge-local.bash tests/test-knowledge-adopt.bash
      tests/test-knowledge-build-scratch.bash tests/test-knowledge-install-unified.bash tests/test-knowledge-install-hosts.bash
      tests/test-knowledge-prefilter.bash tests/test-knowledge-fact-imperative.bash
      tests/test-knowledge-auto-approve.bash tests/test-knowledge-approver-jobs.bash
      tests/test-knowledge-approval-record.bash tests/test-knowledge-approval-delivery.bash
      tests/test-knowledge-receive-failures.bash)
    # Bash files written in this repo: ShellCheck and shfmt -i 2 -ci. Add each new file here.
    new_bash=(plugin/hooks/session-start plugin/mcp/knowledge-mcp knowledge-mcp/bin/knowledge-mcp
      scripts/build-plugin scripts/package-release scripts/with-build-scratch.sh scripts/clean-build-scratch
      scripts/check-diagrams scripts/install-hosts.sh scripts/install-runtime.sh scripts/install-approver-jobs.sh
      scripts/keep-replaced-unit.sh tests/release-smoke.bash install.sh
      knowledge-sync/bin/knowledge-auto-approve knowledge-sync/bin/knowledge-nightly-review
      knowledge-sync/bin/agent-knowledge knowledge-sync/lib/config.sh "${new_tests[@]}")
    client_libs=(knowledge-sync/lib/knowledge-remember-*.sh knowledge-sync/lib/approval-record.sh knowledge-sync/lib/adopt.sh
      knowledge-sync/lib/git-checkout.sh knowledge-sync/lib/git-net.sh knowledge-sync/lib/nightly-agents.sh knowledge-sync/lib/local-*.sh
      knowledge-sync/lib/review-git.sh knowledge-sync/lib/sync-*.sh knowledge-triage/lib/*.sh)
    # Bash files moved from an earlier repository: ShellCheck only, never reformatted, so
    # their history stays readable. Every tests/test-knowledge-*.bash not in new_tests is one.
    moved_bash=(knowledge-semantic/deploy/install.sh knowledge-server/git-shell-commands/knowledge-shell
      knowledge-server/hooks/post-receive knowledge-server/hooks/pre-receive
      knowledge-server/install-server.sh knowledge-server/lib/*.sh
      knowledge-sync/bin/knowledge-review knowledge-sync/bin/knowledge-sync
      knowledge-sync/install.sh knowledge-sync/lib/alert.sh)
    for t in tests/test-knowledge-*.bash; do
      case " ${new_tests[*]} " in *" $t "*) ;; *) moved_bash+=("$t") ;; esac
    done
    jobs="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
    ((jobs > 8)) && jobs=8
    sc_args=()
    # Source the libraries through the entry points that supply their variables, plus shared test helpers.
    for f in scripts/install-hosts.sh \
      knowledge-sync/bin/{knowledge-remember,agent-knowledge,knowledge-sync,knowledge-review,knowledge-auto-approve,knowledge-nightly-review} \
      tests/test-knowledge-remember.bash; do
      sc_args+=(-ax "$f")
    done
    for f in "${moved_bash[@]}" "${new_bash[@]}" knowledge-server/setup/*.sh; do
      sc_args+=(-x "$f")
    done
    printf '%s\0' "${sc_args[@]}" | xargs -0 -P "$jobs" -n 2 shellcheck
    if command -v shfmt >/dev/null; then shfmt=(shfmt); else shfmt=(uvx --from shfmt-py shfmt); fi
    out="$("${shfmt[@]}" -l -i 2 -ci "${new_bash[@]}" "${client_libs[@]}" scripts/install-host-receipt.sh tests/test-lib.bash tests/receive-fixture.bash tests/kill-git.bash tests/auto-approve-fixture.bash knowledge-server/lib/fact-imperative.sh knowledge-server/setup/*.sh knowledge-server/hooks/receive-policy.sh)"
    if [ -n "$out" ]; then printf 'shfmt would reformat:\n%s\n' "$out"; exit 1; fi

# Lint, type check and test knowledge-semantic
[positional-arguments]
test-semantic *args:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv -f knowledge-semantic/justfile lint typecheck test "$@"

# Lint, type check and test knowledge-mcp
[positional-arguments]
test-mcp *args:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv -f knowledge-mcp/justfile lint typecheck test "$@"

# Run every tests/test-knowledge-*.bash, even after one fails, then name the failed ones
test-bash:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test-bash

# Collect Bash suite failures before returning a failing status
_test-bash:
    #!/usr/bin/env bash
    set -euo pipefail
    # Version-manager shims (mise, asdf) write their own state under the isolated HOME and
    # XDG directories the suites create, and may install tools. Run the suites without them.
    clean_path=()
    IFS=: read -ra entries <<<"$PATH"
    for d in "${entries[@]}"; do
      case "$d" in */shims) ;; *) clean_path+=("$d") ;; esac
    done
    PATH="$(IFS=:; printf '%s' "${clean_path[*]-}")"
    export PATH
    for tool in bash git jq; do
      command -v "$tool" >/dev/null ||
        { printf '%s is only reachable through a version-manager shim; the Bash suites run without shims.\n' "$tool" >&2; exit 1; }
    done
    jobs="${BASH_TEST_JOBS:-6}"
    if [[ ! $jobs =~ ^[1-9][0-9]*$ ]]; then
      printf 'BASH_TEST_JOBS must be a positive integer, got: %s\n' "$jobs" >&2
      exit 2
    fi
    shopt -s nullglob
    suites=(tests/test-knowledge-*.bash)
    if [ "${#suites[@]}" -eq 0 ]; then
      printf 'No tests/test-knowledge-*.bash suites found.\n' >&2
      exit 1
    fi
    run_dir="$(mktemp -d)"
    pids=()
    cleanup() {
      if [ "${#pids[@]}" -gt 0 ]; then
        kill "${pids[@]}" 2>/dev/null || true
      fi
      rm -rf -- "$run_dir"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # Launch the longest suites first so slow suites do not sit at the tail; print in sorted order.
    slow_first=(
      tests/test-knowledge-approval-record.bash
      tests/test-knowledge-sync.bash
      tests/test-knowledge-auto-approve.bash
      tests/test-knowledge-remember.bash
      tests/test-knowledge-review.bash
      tests/test-knowledge-pre-receive.bash
      tests/test-knowledge-plugin.bash
      tests/test-knowledge-approval-delivery.bash
    )
    launch_order=()
    for s in "${slow_first[@]}"; do
      for i in "${!suites[@]}"; do
        if [[ ${suites[$i]} == "$s" ]]; then
          launch_order+=("$i")
          break
        fi
      done
    done
    for i in "${!suites[@]}"; do
      seen=0
      for j in "${launch_order[@]}"; do
        if [[ $i == "$j" ]]; then
          seen=1
          break
        fi
      done
      [[ $seen -eq 1 ]] || launch_order+=("$i")
    done
    active=0
    for idx in "${launch_order[@]}"; do
      while ((active >= jobs)); do
        wait -n || true
        active=$((active - 1))
      done
      suite="${suites[$idx]}"
      suite_tmp="$run_dir/tmp-$idx"
      mkdir -p "$suite_tmp"
      (
        t0="${EPOCHREALTIME:-$SECONDS}"
        rc=0
        TMPDIR="$suite_tmp" bash "$suite" >"$run_dir/log-$idx" 2>&1 || rc=$?
        t1="${EPOCHREALTIME:-$SECONDS}"
        printf '%d\n' "$rc" >"$run_dir/rc-$idx"
        LC_ALL=C awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.2f\n", b - a }' >"$run_dir/sec-$idx"
      ) &
      pids+=("$!")
      active=$((active + 1))
    done
    for pid in "${pids[@]}"; do
      wait "$pid" || true
    done
    pids=()
    failed=()
    for i in "${!suites[@]}"; do
      t="${suites[$i]}"
      rc=1
      [[ -f "$run_dir/rc-$i" ]] && rc="$(<"$run_dir/rc-$i")"
      elapsed="?"
      [[ -f "$run_dir/sec-$i" ]] && elapsed="$(<"$run_dir/sec-$i")"
      status=PASS
      if [[ $rc -ne 0 ]]; then
        status=FAIL
        failed+=("$t")
      fi
      printf '== %s (%ss, %s)\n' "$t" "$elapsed" "$status"
      [[ -f "$run_dir/log-$i" ]] && cat "$run_dir/log-$i"
    done
    if [ "${#failed[@]}" -gt 0 ]; then
      printf 'FAILED suites:\n'
      printf '  %s\n' "${failed[@]}"
      exit 1
    fi

# Re-render docs/diagrams/*.svg from their PlantUML sources
diagrams:
    scripts/check-diagrams --write

# Check that docs/diagrams/*.svg match their PlantUML sources
diagrams-check:
    scripts/check-diagrams

# Check documentation and links in strict mode
agent-practice-docs:
    agent-practice-docs check --strict --summary

# Rebuild the local documentation index
agent-practice-docs-reindex:
    agent-practice-docs reindex

# Check the enforced growth limits. Pass --full to include slower checks.
[positional-arguments]
sprawl *args:
    {{ SPRAWL }} check --no-update "$@"

# Time two full CI runs without a warmup to stay within the 30-minute limit. Keep this out of ci.
[positional-arguments]
sprawl-perf *args:
    @agent-practice-sprawl perf --no-update "$@"

# Run read-only Sprawl audit against per-language base standards and integration-point complexity.
[positional-arguments]
sprawl-audit *args:
    @{{ SPRAWL }} audit "$@"

# Scan test files statically for monolithic files, assertionless tests, sleep flakiness and tautologies.
[positional-arguments]
test-audit *args:
    #!/bin/sh
    set -eu
    command -v audit-tests >/dev/null || { echo "install audit-tests (from agent-practice-builds)" >&2; exit 1; }
    if [ "$#" -eq 0 ]; then set -- tests knowledge-semantic/tests knowledge-mcp/tests; fi
    exec audit-tests "$@"

# Remove this project's unlocked, marked scratch runs.
clean:
    @scripts/clean-build-scratch agent-knowledge

# Select native test suites using Sprawl's JSON interface. Uncertainty runs every suite.
[positional-arguments]
test-changed base="origin/master":
    #!/usr/bin/env bash
    set -euo pipefail
    full() { echo "test-changed: full suite ($1)" >&2; exec just test; }
    untracked=$(git ls-files --others --exclude-standard) || full inventory
    [[ -z "$untracked" ]] || full untracked
    revision=$(git rev-parse --verify --end-of-options "$1^{commit}") || full base
    git diff --quiet "$revision" -- justfile agent-practice-sprawl.toml ':(glob)**/pyproject.toml' ':(glob)**/uv.lock' ':(glob)**/conftest.py' ':(glob)**/justfile' || full configuration
    report=$("${SPRAWL_BIN:-agent-practice-sprawl}" test-select --base "$revision" --format json) || full selector
    selection=$(jq -ers '
        select(length == 1) | .[0] |
        select(.mode == "selected" and (.tests | type == "array" and length > 0)) |
        select(all(.tests[]; type == "string" and test("^[a-zA-Z0-9_./*-]+\\z"))) |
        .tests | unique[]' <<<"$report") || full selection
    semantic=0 mcp=0 shell=0
    while IFS= read -r file; do
        [[ -f $file && ! -L $file ]] || full missing
        case "$file" in
            knowledge-semantic/tests/test_*.py) semantic=1 ;;
            knowledge-mcp/tests/test_*.py) mcp=1 ;;
            tests/test-knowledge-*.bash) shell=1; mcp=1 ;;
            *) full unmapped ;;
        esac
    done <<<"$selection"
    suites=()
    if (( shell )); then suites+=(lint-bash); fi
    if (( semantic )); then suites+=(test-semantic); fi
    if (( mcp )); then suites+=(test-mcp); fi
    if (( shell )); then suites+=(test-bash); fi
    exec just "${suites[@]}"
