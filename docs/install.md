---
kind: runbook
status: active
last_verified: 2026-12-16
---
# Install and configure Agent Practice Shared Knowledge

## Trigger

Use this guide for a fresh offline installation, to connect a Git remote, or to adopt an existing facts checkout. The release contains the commands. Each user selects their own facts, Git identity, and integrations.

## Preconditions

Use Linux with Bash, Git, jq, flock, standard GNU command-line utilities, and the `en_US.UTF-8` locale, which the credential check needs on clients and on a managed server. A working SQLite FTS5 installation improves keyword ranking. Git must have a usable author and committer before setup can make the initial commit.

### Get a release checkout

When building from a source checkout, choose a release tag. Obtain the versioned archive directly, or build it from that checkout with `just package`. Run the installer from the tagged checkout or unpacked archive. It copies the runtime into `${XDG_DATA_HOME:-$HOME/.local/share}/agent-practices/agent-practice-shared-knowledge/`. It links `agent-knowledge`, `knowledge-remember`, `knowledge-sync`, `knowledge-review`, `knowledge-auto-approve`, and `knowledge-nightly-review` into `~/.local/bin`.

## Steps

### Create a local facts checkout

```sh
./install.sh --setup
export PATH="$HOME/.local/bin:$PATH"
agent-knowledge doctor
printf '%s\n' 'The guide is in docs/.' |
  knowledge-remember fact guide-location --writer agent:demo --scope project:sample
knowledge-remember search --scope project:sample guide
knowledge-remember show guide-location
```

Setup defaults to `main`. To choose a different branch for a new checkout,
install without `--setup`, then run `agent-knowledge setup --branch BRANCH`.
If Git identity settings are missing, follow the diagnostic and rerun setup.
Repeating setup reuses the same checkout.

The installer exits 3, after installing, when sync is off on a machine that synced
before: it has a `knowledge-sync.timer` unit, or `~/.agents/common` has a Git remote.
New facts stay local until you [adopt the checkout](#adopt-an-existing-checkout) with
a sync mode.

### Choose hosts or preview an install

By default, `--host auto` registers plugins for each supported host on your PATH. The CLI install also works on machines without an agent host. The plugin MCP server needs Python 3.13 or later.

| Command | Result |
| --- | --- |
| `./install.sh --host codex,agy --dry-run` | Preview installation for Codex and Antigravity without changing files or registrations. |
| `./install.sh --host claude --host grok` | Register Claude Code and Grok. An explicitly selected host must be on your PATH. |
| `./install.sh --host all` | Require all four host commands before installing. |
| `./install.sh --host none` | Install the commands and skip host registration. The aliases `--cli-only` and `--user` do the same. |
| `./install.sh --host codex --skip-cli` | Install the Codex integration and skip the command links. |

Add `--setup` to initialize a facts checkout during installation. Otherwise, run `agent-knowledge setup` when you are ready. From a release checkout, `just install` accepts the same flags.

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

For a managed server, run setup with `--transport managed` and the server's
branch and remote. Enroll the client key before syncing. The server operator
sets the permitted Git identities and pins the owner keys by SHA256 fingerprint
in the trusted server settings. [Managed server guide](../knowledge-server/README.md)

### Schedule Git sync

With manual or on-write sync enabled, Linux users with a systemd user manager can schedule the same command every five minutes. Run these commands from a release directory you will keep. Systemd links directly to the unit files. The service reads the default user config. For a custom file, set `KNOWLEDGE_CONFIG` to its absolute path in a service drop-in.

```sh
systemctl --user link "$PWD/knowledge-sync/systemd/knowledge-sync.service" "$PWD/knowledge-sync/systemd/knowledge-sync.timer"
systemctl --user daemon-reload
systemctl --user enable --now knowledge-sync.timer
systemctl --user list-timers knowledge-sync.timer
```

To stop scheduled sync, run `systemctl --user disable --now knowledge-sync.timer`.

### Run auto-approval and the nightly review

Keep the approver key on one machine only. When `~/.ssh/id_ed25519_knowledge_approver` exists, `./install.sh` copies the `knowledge-auto-approve` and `knowledge-nightly-review` user units into `$XDG_CONFIG_HOME/systemd/user`, then enables and starts each timer that was not there before. A later install replaces a unit that differs from the release and keeps your drop-ins. It saves the replaced unit in `$XDG_STATE_HOME/installed-components/agent-knowledge/approver-jobs-replaced`, and moves a `KNOWLEDGE_REPO` or `KNOWLEDGE_CONFIG` that the unit set to the drop-in `10-knowledge-checkout.conf`. Uninstalling keeps the saved units. It leaves a stopped or disabled timer as it is, and never touches a masked unit. Without the key, the installer leaves any existing units alone. `--skip-cli` skips this step.

Both jobs read the default user config, which must use managed sync for approvals. For a custom file, set `KNOWLEDGE_CONFIG` to its absolute path in a drop-in for each service. [What each job does](../knowledge-sync/README.md#approve-proposals-automatically)

```sh
systemctl --user list-timers knowledge-auto-approve.timer knowledge-nightly-review.timer
```

To pause them, run `systemctl --user disable --now` with the same two timer names. `./install.sh --uninstall` stops and removes the units it installed.

### Add optional services

- To add a host later, rerun the installer with its name, such as `./install.sh --host codex`. To check the connection, see the [agent plugin guide](../plugin/README.md).
- To enable semantic search, set `semantic.enabled` to `true` and `semantic.url` to your service endpoint. The service indexes the checkout on its own host. An empty `KNOWLEDGE_SEMANTIC_URL` or the per-query `--keyword` option selects local keyword search. See the [semantic service guide](../knowledge-semantic/README.md).
- To inspect a shared review window before opening individual records, use
  `knowledge-review prefilter`. Add `--no-sync --keyword` to use local history
  and local matching only. [Prefilter options and exit codes](../knowledge-sync/README.md#prefilter-changes-before-review)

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

Before cutover, save the previous launchers, receipt, and config. Record which jobs are enabled and running. Run `./install.sh --host none` to migrate command links recorded by the previous installer. If the installer reports a conflicting launcher, inspect it before moving it aside. Verify the installed commands against the original checkout. Test each retained integration before switching the next machine.

## Verification

The sample search prints `guide-location [sample]: The guide is in docs/.`. Use `show` to verify its writer and contents. For hosted sync, check the remote branch and read the same fact from a second clone. For an adapter, list the sample project's facts in a new session.

## Rollback

Run `./install.sh --uninstall --dry-run` to preview removal. Run `./install.sh --uninstall` to remove the installed commands and registrations for detected hosts. To remove one host and keep the commands, run `./install.sh --uninstall --host codex --skip-cli`. Replace `codex` with the host name. The installer retains the runtime while registered hosts or command links need it. Your configuration and facts checkout stay in place.

Keep the previous release and record which command links, hook files, user units, and plugin registrations were in use before changing them. Stop newly enabled jobs, restore the earlier config and launchers, then restore the prior integrations and timer state. Verify the old CLI reads the same facts checkout and any pending commits are present.
