# agent-knowledge gate. `make test` runs every check.
SHELL := /bin/bash
.ONESHELL:
.PHONY: test test-bash test-semantic test-mcp lint-bash sprawl

# New test files: shfmt applies to them, so they stay out of MOVED_BASH.
NEW_TESTS := tests/test-knowledge-plugin.bash tests/test-knowledge-docs.bash tests/test-knowledge-semantic-install.bash \
  tests/test-knowledge-project-names.bash
# Bash files moved from machine-configuration-common: ShellCheck only, never reformatted, so
# their history stays readable.
MOVED_BASH := knowledge-semantic/deploy/install.sh knowledge-server/git-shell-commands/knowledge-shell \
  knowledge-server/hooks/post-receive knowledge-server/hooks/pre-receive knowledge-server/install-server.sh \
  $(wildcard knowledge-server/lib/*.sh) $(wildcard knowledge-sync/bin/*) knowledge-sync/install.sh \
  knowledge-sync/lib/alert.sh \
  $(filter-out $(NEW_TESTS),$(wildcard tests/test-knowledge-*.bash))
# Bash files written in this repo: ShellCheck and shfmt -i 2 -ci. Add each new file here.
NEW_BASH := plugin/hooks/session-start plugin/mcp/knowledge-mcp knowledge-mcp/bin/knowledge-mcp scripts/build-plugin $(NEW_TESTS)
SHFMT := $(shell command -v shfmt || echo uvx --from shfmt-py shfmt)

# Compare the tree with the sprawl limits and baseline. Observe mode, so it reports and never fails;
# it is not part of `test` yet. Pass options with ARGS, for example `make sprawl ARGS=--full`.
SPRAWL := /home/ntw/.claude/plugins/marketplaces/agent-plugins-local/plugins/sprawl/scripts/sprawl
sprawl:
	$(SPRAWL) check $(ARGS)

# test-mcp runs before test-bash: uv creates knowledge-mcp/.venv, whose python
# tests/test-knowledge-project-names.bash uses to run the MCP server.
test: lint-bash test-semantic test-mcp test-bash

# Runs every suite even when one fails, then names the failed ones and exits 1.
test-bash:
	set -euo pipefail
	failed=()
	for t in tests/test-knowledge-*.bash; do
	  echo "== $$t"
	  if ! bash "$$t"; then failed+=("$$t"); fi
	done
	if [ "$${#failed[@]}" -gt 0 ]; then
	  printf 'FAILED suites:\n'
	  printf '  %s\n' "$${failed[@]}"
	  exit 1
	fi

test-semantic:
	$(MAKE) -C knowledge-semantic lint typecheck test

test-mcp:
	if [ -f knowledge-mcp/Makefile ]; then $(MAKE) -C knowledge-mcp lint typecheck test; fi

lint-bash:
	set -euo pipefail
	shellcheck -x $(MOVED_BASH) $(NEW_BASH)
	if [ -n "$(strip $(NEW_BASH))" ]; then
	  out="$$($(SHFMT) -l -i 2 -ci $(NEW_BASH))"
	  if [ -n "$$out" ]; then printf 'shfmt would reformat:\n%s\n' "$$out"; exit 1; fi
	fi
