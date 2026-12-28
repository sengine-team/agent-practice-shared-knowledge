---
kind: reference
status: active
last_verified: 2026-12-16
---
# Managed Git server

Use the managed Git server when authenticated keys need different push permissions.
The server runs Git over SSH and checks every push to its protected branch.

## Configure the service account and repository

1. Copy the server settings template outside the release directory. Choose a dedicated
   account and home, a bare repository name, and a branch. Set `owner_email`, the Git
   email that must appear as both author and committer for owner pushes. Set `agent_email`
   and `approver_email` if those roles use different Git identities. Both default to
   `owner_email`. [Server settings template](server.conf)
2. Place enrolled public keys in a separate operator-owned directory. Set
   `owner_fingerprints` to the comma-separated OpenSSH SHA256 fingerprints of
   all enrolled owner keys. Set `allowed_from` to restrict owner and agent
   logins to a comma-separated list of IP addresses or CIDRs. Configure
   `approver_from` before adding an approver key. [Key enrollment](keys/README.md)
3. Run the installer as root from the selected release. The resolved
   `--config` file and its ancestor directories must be root-owned and
   writable only by root. Use `--print-plan` to see which paths and permissions
   the installer will apply.

   ```sh
   ./knowledge-server/install-server.sh --config "$SERVER_CONFIG" --keys "$PUBLIC_KEYS" --print-plan
   ./knowledge-server/install-server.sh --config "$SERVER_CONFIG" --keys "$PUBLIC_KEYS"
   ```

4. Apply the SSH settings template for the service account. If your SSH configuration
   has an `AllowUsers` list, include the new account with its intended source
   restrictions. Keep the service account's SSH authorization in the generated
   `authorized_keys` file so each key has a forced role. Validate the SSH configuration
   with `sshd -t` before reloading the SSH service. [SSH settings template](sshd/21-knowledge-git.conf)
5. Add the remote to an existing facts checkout. Seed the selected branch with the
   owner key and the configured owner Git identity. Agent and approver keys can
   push after the branch exists.

   ```sh
   git -C "$FACTS_REPO" remote add managed "$FACTS_REMOTE_URL"
   git -C "$FACTS_REPO" push managed "HEAD:refs/heads/$FACTS_BRANCH"
   ```

To change settings or enroll keys, edit the operator files and rerun the installer.
Use the same home and repository settings to keep the existing history.

## Onboarding

Enroll one agent key per client and configure SSH to use it for the Git remote.
Set the checkout's Git author and committer to the email allowed for agent pushes.
Select the server's branch and remote when you configure the client.

An agent key may push only fast-forward updates to the managed branch. Outside `agents/` and
`knowledge/`, it may add, change, delete or rename regular and executable files, so agents can
push code. Under `knowledge/`, it may only add or change facts in `knowledge/facts/`, proposals
in `knowledge/inbox/`, and regular files directly in `knowledge/` with no subfolder, such as
`knowledge/README.md`. Keep those top-level files non-executable and reserve
the names `decisions`, `rejected`, `facts`, and `inbox` in any case. It may not
delete or rename those top-level files. Under `agents/`, it may
only add cases in `agents/cases/`. `agents/`, `knowledge/decisions/` and `knowledge/rejected/`
change only through the owner key or an approved proposal, whatever the case of the folder name.
The hook refuses agent merges, symlinks and submodules everywhere. It refuses a credential or an
invalid fact from any key.

```sh
agent-knowledge setup --sync manual --remote managed --branch "$FACTS_BRANCH" --transport managed
```

The resulting client config has a `sync` object like this.

```json
{"mode":"manual","remote":"managed","transport":"managed"}
```

Run `knowledge-sync` to check the connection. To schedule sync, install the
`knowledge-sync.service` and `knowledge-sync.timer` user units, then run
`systemctl --user daemon-reload` and `systemctl --user enable --now knowledge-sync.timer`.
The service invokes `~/.local/bin/knowledge-sync` with the user's configuration.
[User units](../knowledge-sync/systemd/)

### Rename the branch from main to master

The installer records the branch as `knowledge.branch` in the repo config. A repo without that
setting uses the branch its `HEAD` names when that is `main` or `master`. To rename, set
`branch=master` in the settings file, run `git branch -m main master` in the bare repo, and rerun
the installer. The installer refuses to point `HEAD` at a branch the repo lacks while its current
branch holds commits. A client still set to `main` then stops with exit 2 and names the two steps
that follow the rename: `git branch -m main master` in the checkout, then
`agent-knowledge setup --branch master`.

### Configure managed sync and alerts

Managed clients can save rejected or conflicting commits to a server conflict branch.
Set `knowledge.regenerateInstructions` to `true` in the checkout's local Git config
if sync and review should also invoke `install-agent-instructions` after a rule
change. This requires that command on the client's path. To handle sync alerts, set
`KNOWLEDGE_ALERT_COMMAND` to an executable name or path, or set
`knowledge.alertCommand` in the checkout's local Git config. The environment takes
precedence. The command receives the alert ID, title and body as three arguments.
If the command is unset, fails or exceeds `KNOWLEDGE_ALERT_TIMEOUT` (30 seconds by
default), sync tries `notify-send`. If both delivery methods fail, sync prints the
alert to stderr and keeps conflict alerts queued for retry.
A desktop notification can expire before anyone reads it. To keep alerts until they are read, use a
command that records them in your own store and exits nonzero when it cannot.

A review that is stopped midway can leave uncommitted files in the checkout. Every later sync then
stops, and after the third stop one alert names the files and the command that drops them. Sync
never discards them itself, because they can also be an edit by hand.

Releases before 0.2 took the store's folder from `knowledge.rolloutDir`. That setting is no longer
read. The installer stops when a checkout has it and no `knowledge.alertCommand`.

## Review proposals with a separate SSH identity

Run `knowledge-review approve ID` or `knowledge-review reject ID 'reason'` from a
configured managed checkout. Set the Git author and committer for the push role.
To use an SSH identity different from the remote's normal one, set
`KNOWLEDGE_OWNER_SSH` for the review command. The initial sync uses the regular
Git remote credentials. The review push requires the destination to have the
exact parent of the approval or rejection.

Each SSH key has one role. The commit emails are checked after SSH authentication.

- An **agent** can push the changes listed under [Onboarding](#onboarding) and
  create a conflict branch for its enrolled host.
- An **approver** can push only to the configured branch. The hook reconstructs
  the exact proposal patch, skill decision, or rejection and checks the result.
  Proposal patches must match their hunk line counts before approval can apply them.
- An **owner** can seed the configured branch and push changes to any path,
  subject to fact validation and credential scanning.

The hook checks added or changed text for supported credential patterns. A
rejection names the file and match type while keeping the matched contents private.

## Enable a mirror

To mirror the repository, configure the bare repo's `mirror` remote and arrange
credentials for the service account. The post-receive hook mirrors after a
push to the configured branch or a conflict branch. If you leave the remote
unset, the hook performs no mirror push.

```sh
git config --file "$BARE_REPO/config" remote.mirror.url "$MIRROR_URL"
```

Use `knowledge.mirrorTimeout` in the same Git config to change the default
60-second mirror timeout. The hook records failed mirror pushes in
`mirror.log` inside the bare repository.
