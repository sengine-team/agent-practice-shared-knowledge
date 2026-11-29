---
kind: runbook
status: active
last_verified: 2026-11-29
---
# Install Agent Knowledge

## Trigger

Use this manual to try Agent Knowledge locally, install a client or update a client and its plugins.
The release contains the code. Full fleet use needs a separate facts checkout and access to the
knowledge Git server. Keyword search works with local facts and no server.

## Preconditions

Use Linux with Bash and Git. Fleet installs need a running systemd user manager and `systemctl`.
The installer checks for `jq`, `ssh-keygen`, `flock`, `setsid`, `timeout`, `sed` and `cmp`. It also
checks for `hostname` unless you set `KNOWLEDGE_HOSTNAME`.

Plugins need `jq` to build. Their MCP server needs Python 3.13 or newer. SQLite's FTS5 full-text
search extension is optional.
Docgraph and Sprawl are development checks.

For a fleet install, use a dedicated checkout of the existing facts repository. Confirm that its
`origin` is the knowledge Git server. Arrange enrollment for this host's public key. The installer
sets that checkout's Git identity and SSH command. It also updates the user's command links, timer
and session hooks.

Before an upgrade, save the current links, hook files and receipt.
See the [fleet backup and rollback steps](rollout.md#step-2-install-the-links-and-the-timer-on-each-machine).

## Steps

### Get a release checkout

Pick a published tag and keep the checkout in place. Installed links point back to it. The example
uses `v0.1.3`. Sign in to GitHub CLI with an account that can read the private source repository.

```bash
version=0.1.3
release="$HOME/.local/share/agent-knowledge/$version"
gh repo clone ntwest/agent-knowledge "$release" -- --branch "v$version" --single-branch
git -C "$release" describe --tags --exact-match
```

On a machine without GitHub access, use a bundle of the same tag. The
[offline checkout steps](rollout.md#before-you-start-make-a-release-checkout) show how.

### Try recording and searching local facts

This example creates a scratch facts repo. It runs without the installer, a timer or a remote.

```bash
demo=$(mktemp -d)
git init -q -b main "$demo"
git -C "$demo" config user.name 'Demo user'
git -C "$demo" config user.email 'demo@example.invalid'
git -C "$demo" commit -q --allow-empty -m 'Start local facts demo'
mkdir -p "$demo/knowledge/facts"
KNOWLEDGE_WRITER=agent:demo KNOWLEDGE_HOSTNAME=demo \
  "$release/knowledge-sync/bin/knowledge-remember" --repo "$demo" fact demo --no-sync \
  <<<'The demo uses a local facts checkout.'
"$release/knowledge-sync/bin/knowledge-remember" --repo "$demo" search --keyword demo
```

Expect `demo: The demo uses a local facts checkout.`

### Install a fleet client

Run the installer as the user who will run the client. This example uses the standard fleet facts
checkout. Set `facts_repo` to its actual location before running these commands.

```bash
facts_repo="$HOME/machine-configuration-common"
git -C "$facts_repo" remote get-url origin
KNOWLEDGE_REPO="$facts_repo" "$release/knowledge-sync/install.sh"
```

The installer prints the public key path for a new host. An operator enrolls that key before the
host can sync. See the [server's onboarding notes](../knowledge-server/README.md#onboarding).

### Install an agent plugin

Build the marketplaces as the user who will run the agent. Codex uses the MCP launcher that the
fleet client installs, and the build records its absolute path. Keep the marketplace directories
available for plugin updates.

```bash
markets=$("$release/scripts/build-plugin")
```

On an upgrade, remove the old plugin and its marketplace before adding the new build. For Claude
Code, use these commands:

```bash
claude plugin uninstall agent-knowledge@agent-knowledge-local
claude plugin marketplace remove agent-knowledge-local
```

For Codex, use these commands:

```bash
codex plugin remove agent-knowledge@agent-knowledge-local
codex plugin marketplace remove agent-knowledge-local
```

Add the selected build in Claude Code:

```bash
claude plugin marketplace add "$markets/claude"
claude plugin install agent-knowledge@agent-knowledge-local
```

Add the selected build in Codex:

```bash
codex plugin marketplace add "$markets/codex"
codex plugin add agent-knowledge@agent-knowledge-local
```

In Codex, approve the SessionStart hook in `/hooks`. For Grok, read the
[support notes](grok-support.md) before trying the Claude-format build.

## Verification

Check the client path and version, timer and local fact listing. An empty listing can mean that
the facts checkout is empty.

```bash
readlink -f "$HOME/.local/bin/knowledge-remember"
cat "${XDG_STATE_HOME:-$HOME/.local/state}/installed-components/knowledge-sync/version"
systemctl --user is-active knowledge-sync.timer
"$HOME/.local/bin/knowledge-remember" --repo "$facts_repo" index
```

After key enrollment, run `knowledge-sync --repo "$facts_repo"`. Check the timer's service log
with `journalctl --user -u knowledge-sync.service -n 20`.

Test an installed plugin in a new agent session. Check `/mcp` for `knowledge`, then call
`knowledge_index` against a project you know.

## Rollback

Keep the last working release checkout and its marketplace build. Return to that release and
reinstall the client and plugin together. Use the [fleet rollback steps](rollout.md#step-2-install-the-links-and-the-timer-on-each-machine)
to restore saved files and links. Remove a checkout only after confirming that no link, unit or
marketplace uses it.
