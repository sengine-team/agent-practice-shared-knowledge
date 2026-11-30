set dotenv-filename := ".env.just"

# agent-knowledge task runner. `just` lists the recipes; `just ci` is the full gate.

set shell := ["bash", "-euo", "pipefail", "-c"]

SPRAWL := 'sprawl'

# List recipes
default:
    @just --list --unsorted

# Full gate; run before every commit
ci:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _ci

_ci: _test agentic-docs (sprawl "--full" "--strict" "--no-update")

# test-mcp runs before test-bash: uv creates knowledge-mcp/.venv, whose python
# tests/test-knowledge-project-names.bash uses to run the MCP server.
# Package the checked-in runtime and user manuals
package:
    @scripts/with-build-scratch.sh scripts/package-release

# Test the committed archive in a fresh, disposable home
test-release:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test-release

_test-release:
    bash tests/release-smoke.bash "$(scripts/package-release)"

# Lint the Bash, then run every test suite
test:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test

_test: lint-bash test-semantic test-mcp _test-bash

# ShellCheck every Bash file, and shfmt the files written in this repo
lint-bash:
    #!/usr/bin/env bash
    set -euo pipefail
    # New test files: shfmt applies to them, so they stay out of moved_bash.
    new_tests=(tests/test-knowledge-plugin.bash tests/test-knowledge-docs.bash
      tests/test-knowledge-semantic-install.bash tests/test-knowledge-project-names.bash
      tests/test-knowledge-config.bash tests/test-knowledge-local.bash tests/test-knowledge-adopt.bash
      tests/test-knowledge-build-scratch.bash)
    # Bash files written in this repo: ShellCheck and shfmt -i 2 -ci. Add each new file here.
    new_bash=(plugin/hooks/session-start plugin/mcp/knowledge-mcp knowledge-mcp/bin/knowledge-mcp
      scripts/build-plugin scripts/package-release scripts/with-build-scratch.sh tests/release-smoke.bash install.sh
      knowledge-sync/bin/agent-knowledge knowledge-sync/lib/config.sh "${new_tests[@]}")
    client_libs=(knowledge-sync/lib/knowledge-remember-*.sh knowledge-sync/lib/adopt.sh
      knowledge-sync/lib/git-checkout.sh knowledge-sync/lib/local-*.sh
      knowledge-sync/lib/review-git.sh knowledge-sync/lib/sync-*.sh)
    # Bash files moved from machine-configuration-common: ShellCheck only, never reformatted, so
    # their history stays readable. Every tests/test-knowledge-*.bash not in new_tests is one.
    moved_bash=(knowledge-semantic/deploy/install.sh knowledge-server/git-shell-commands/knowledge-shell
      knowledge-server/hooks/post-receive knowledge-server/hooks/pre-receive
      knowledge-server/install-server.sh knowledge-server/lib/*.sh
      knowledge-sync/bin/knowledge-review knowledge-sync/bin/knowledge-sync
      knowledge-sync/install.sh knowledge-sync/lib/alert.sh)
    for t in tests/test-knowledge-*.bash; do
      case " ${new_tests[*]} " in *" $t "*) ;; *) moved_bash+=("$t") ;; esac
    done
    shellcheck -x "${moved_bash[@]}" "${new_bash[@]}"
    # Source the libraries through the entry points that supply their variables.
    shellcheck -ax knowledge-sync/bin/{knowledge-remember,agent-knowledge,knowledge-sync,knowledge-review}
    # Check the shared test helpers with a caller that consumes their outputs.
    shellcheck -ax tests/test-knowledge-remember.bash
    shellcheck -x knowledge-server/setup/*.sh
    if command -v shfmt >/dev/null; then shfmt=(shfmt); else shfmt=(uvx --from shfmt-py shfmt); fi
    out="$("${shfmt[@]}" -l -i 2 -ci "${new_bash[@]}" "${client_libs[@]}" tests/test-lib.bash knowledge-server/setup/*.sh)"
    if [ -n "$out" ]; then printf 'shfmt would reformat:\n%s\n' "$out"; exit 1; fi

# Lint, type check and test knowledge-semantic
test-semantic:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv -f knowledge-semantic/justfile lint typecheck test

# Lint, type check and test knowledge-mcp
test-mcp:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv -f knowledge-mcp/justfile lint typecheck test

# Run every tests/test-knowledge-*.bash, even after one fails, then name the failed ones
test-bash:
    @scripts/with-build-scratch.sh "{{ just_executable() }}" --no-dotenv _test-bash

_test-bash:
    #!/usr/bin/env bash
    set -euo pipefail
    failed=()
    for t in tests/test-knowledge-*.bash; do
      echo "== $t"
      if ! bash "$t"; then failed+=("$t"); fi
    done
    if [ "${#failed[@]}" -gt 0 ]; then
      printf 'FAILED suites:\n'
      printf '  %s\n' "${failed[@]}"
      exit 1
    fi

# Compatibility aliases for existing callers
alias docgraph := agentic-docs
alias docgraph-reindex := agentic-docs-reindex

# Check documentation and links in strict mode
agentic-docs:
    agentic-docs check --strict --summary

# Rebuild the local documentation index
agentic-docs-reindex:
    agentic-docs reindex

# Report growth findings in observe mode. Pass --full to include slower checks.
sprawl *ARGS:
    {{ SPRAWL }} check {{ ARGS }}
