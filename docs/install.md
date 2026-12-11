---
kind: runbook
status: active
last_verified: 2026-11-29
---
# Install and configure Agent Practice Shared Knowledge

## Trigger

Use this guide for a fresh offline installation, to connect a Git remote, or to adopt an existing facts checkout. The release contains the commands. Each user selects their own facts, Git identity, and integrations.

## Preconditions

Use Linux with Bash, Git, jq, flock, and standard GNU command-line utilities. A working SQLite FTS5 installation improves keyword ranking. Git must have a usable author and committer before setup can make the initial commit.

### Get a release checkout

Choose a release tag when building from a source checkout. Obtain the versioned archive directly, or build it from that checkout with `just package`. Unpack it in a permanent, user-owned release directory. The installed commands refer back to that directory. Run the following from the unpacked release.

## Steps

### Create a local facts checkout

```sh
./install.sh --user
export PATH="$HOME/.local/bin:$PATH"
agent-knowledge setup
agent-knowledge doctor
printf '%s\n' 'The guide is in docs/.' |
  knowledge-remember fact guide-location --writer agent:demo --scope project:sample
knowledge-remember search --scope project:sample guide
knowledge-remember show guide-location
```

Setup initializes the checkout on `main`. If identity settings are missing, follow its diagnostic and rerun setup. Repeating setup reuses the same checkout.

### Upgrade a shared store to typed scopes

Upgrade the server validator, semantic service, CLI readers and every client that updates
facts, including installed plugin bundles, before writing typed scopes. Older clients can
silently drop the scope when updating a fact. Legacy project fields remain readable.
Existing stores need no bulk rewrite.

### Find or change your configuration

The default file is `$XDG_CONFIG_HOME/agent-knowledge/config.json`, with `~/.config` as the fallback root. To select another file, use `--config FILE` or set `KNOWLEDGE_CONFIG`. The flag takes precedence. The minimal versioned settings look like this:

```json
{
  "version": 1,
  "facts_repo": "agent-knowledge/facts",
  "sync": { "mode": "off" },
  "semantic": { "enabled": false }
}
```

An absolute facts path selects that directory. A relative path in the file is relative to `$XDG_DATA_HOME`, which defaults to `~/.local/share`. An explicit `--repo` or `KNOWLEDGE_REPO` is relative to the caller's directory. A per-command setting wins over the environment, then the file, then the default. Run `agent-knowledge doctor` to see the selected values and their sources.

Set `host` to choose a stable machine label, or override it with `KNOWLEDGE_HOSTNAME`. Fact writes accept `--machine` for a single record. Each writer supplies its own label. Git keeps author, committer, remote URLs, and authentication settings. Keep private keys and tokens in the usual SSH agent or Git credential helper.

### Enable GitHub or another Git host

Create an empty private repository with the Git host you choose. Put its SSH or HTTPS clone URL in `FACTS_REMOTE_URL`. Run the following **in the facts checkout** shown by `doctor`. Choose the branch and remote you intend to share. The initial push includes the checkout's history.

```sh
git remote add origin "$FACTS_REMOTE_URL"
agent-knowledge setup --sync manual --remote origin --branch main
knowledge-sync
```

The first sync can publish to an empty hosted remote. Subsequent syncs exchange commits on the selected branch. To join a populated repository with another history, clone it first and explicitly adopt that checkout. Ordinary Git uses the host's push permissions. Reviewers who need separate agent and approver privileges can configure the [managed Git server](../knowledge-server/README.md).

In `manual` mode, facts commit locally until you run `knowledge-sync`. Select `on-write` to attempt delivery after each write. A push failure leaves the committed fact available for retry. Return to local-only operation with `agent-knowledge setup --sync off`.

### Schedule Git sync

With manual or on-write sync enabled, Linux users who have a systemd user manager can schedule the same command every five minutes. Run these commands from the unpacked release. The service reads the default user config. For a custom file, set `KNOWLEDGE_CONFIG` to its absolute path in a service drop-in.

```sh
systemctl --user link "$PWD/knowledge-sync/systemd/knowledge-sync.service" "$PWD/knowledge-sync/systemd/knowledge-sync.timer"
systemctl --user daemon-reload
systemctl --user enable --now knowledge-sync.timer
systemctl --user list-timers knowledge-sync.timer
```

To stop scheduled sync, run `systemctl --user disable --now knowledge-sync.timer`.

### Add optional services

- Build the agent adapters with `scripts/build-plugin` and register only the host you use. Follow the destination-specific registration steps in the [agent plugin guide](../plugin/README.md).
- To enable semantic search, set `semantic.enabled` to `true` and `semantic.url` to your service endpoint. The service indexes the checkout on its own host. An empty `KNOWLEDGE_SEMANTIC_URL` or the per-query `--keyword` option selects local keyword search. See the [semantic service guide](../knowledge-semantic/README.md).

### Adopt an existing checkout

Start from the unpacked new release, before replacing any installed command. Set `FACTS_CHECKOUT` to the existing checkout and run the preview. The direct path lets you try the new version while the prior launchers are still active.

```sh
./knowledge-sync/bin/agent-knowledge setup --adopt --dry-run --repo "$FACTS_CHECKOUT"
```

By default, adoption checks the legacy link at `~/.agents/common`. Set `KNOWLEDGE_LEGACY_LINK` if your installation uses a different path.

Check the repo path, remote, branch, older hooks, and timer targets. Record HEAD, Git status, and a known fact. Applying these settings writes the user config. The local-only default suits a single machine. For existing managed sync, preview and apply with the same explicit `--sync`, `--remote`, `--branch`, and `--transport managed` choices.

```sh
./knowledge-sync/bin/agent-knowledge setup --adopt --repo "$FACTS_CHECKOUT"
./knowledge-sync/bin/agent-knowledge doctor
```

Before cutover, save the previous launchers, receipt, and config. Record which jobs are enabled and running. Move aside only the command links and receipt the new installer would replace, then run `./install.sh --user`. Verify the installed commands against the original checkout and test each retained integration before switching the next machine.

## Verification

The sample search prints `guide-location [sample]: The guide is in docs/.`. Use `show` to verify its writer and contents. For hosted sync, check the remote branch and read the same fact from a second clone. For an adapter, list the sample project's facts in a new session.

## Rollback

Keep the previous release and record which command links, hook files, user units, and plugin registrations were in use before changing them. Stop newly enabled jobs, restore the earlier config and launchers, then restore the prior integrations and timer state. Verify the old CLI reads the same facts checkout and any pending commits are present.
