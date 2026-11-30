# agent-knowledge task runner. `just` lists the recipes; `just ci` is the full gate.

set shell := ["bash", "-euo", "pipefail", "-c"]

SPRAWL := 'sprawl'

# List recipes
default:
    @just --list --unsorted

# Full gate; run before every commit
ci: test agentic-docs (sprawl "--full" "--strict" "--no-update")

# test-mcp runs before test-bash: uv creates knowledge-mcp/.venv, whose python
# tests/test-knowledge-project-names.bash uses to run the MCP server.
# Lint the Bash, then run every test suite
test: lint-bash test-semantic test-mcp test-bash

# ShellCheck every Bash file, and shfmt the files written in this repo
lint-bash:
    #!/usr/bin/env bash
    set -euo pipefail
    # New test files: shfmt applies to them, so they stay out of moved_bash.
    new_tests=(tests/test-knowledge-plugin.bash tests/test-knowledge-docs.bash
      tests/test-knowledge-semantic-install.bash tests/test-knowledge-project-names.bash)
    # Bash files written in this repo: ShellCheck and shfmt -i 2 -ci. Add each new file here.
    new_bash=(plugin/hooks/session-start plugin/mcp/knowledge-mcp knowledge-mcp/bin/knowledge-mcp
      scripts/build-plugin "${new_tests[@]}")
    remember_libs=(knowledge-sync/lib/knowledge-remember-*.sh)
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
    # These libraries share the CLI's context. Lint them through their source directives.
    shellcheck -ax knowledge-sync/bin/knowledge-remember
    if command -v shfmt >/dev/null; then shfmt=(shfmt); else shfmt=(uvx --from shfmt-py shfmt); fi
    out="$("${shfmt[@]}" -l -i 2 -ci "${new_bash[@]}" "${remember_libs[@]}")"
    if [ -n "$out" ]; then printf 'shfmt would reformat:\n%s\n' "$out"; exit 1; fi

# Lint, type check and test knowledge-semantic
test-semantic:
    {{ just_executable() }} -f knowledge-semantic/justfile lint typecheck test

# Lint, type check and test knowledge-mcp
test-mcp:
    {{ just_executable() }} -f knowledge-mcp/justfile lint typecheck test

# Run every tests/test-knowledge-*.bash, even after one fails, then name the failed ones
test-bash:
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
