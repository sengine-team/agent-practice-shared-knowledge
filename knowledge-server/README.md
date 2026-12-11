---
kind: reference
status: active
last_verified: 2026-11-29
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
2. Place enrolled public keys in a separate operator-owned directory. Set `allowed_from`
   to restrict owner and agent logins to a comma-separated list of IP addresses or CIDRs.
   Configure `approver_from` before adding an approver key. [Key enrollment](keys/README.md)
3. Run the installer as root from the selected release. Use `--print-plan` to check
   which paths and permissions it will apply.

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

```sh
agent-knowledge setup --sync manual --remote managed --branch "$FACTS_BRANCH"
```

Set `sync.transport` to `"managed"` in the client JSON config. The client configuration
then has a `sync` object like the following.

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

Managed clients can save rejected or conflicting commits to a server conflict branch.
Set `knowledge.regenerateInstructions` to `true` in the checkout's local Git config
if sync and review should also invoke `install-agent-instructions` after a rule
change. This requires that command on the client's path. To handle sync alerts, set
`KNOWLEDGE_ALERT_COMMAND` to an executable name or path, or set
`knowledge.alertCommand` in the checkout's local Git config. The environment takes
precedence. The command receives the alert ID, title and body as three arguments.
If the command is unset or fails, sync tries `notify-send`, then writes to stderr.

## Review proposals with a separate SSH identity

Run `knowledge-review approve ID` or `knowledge-review reject ID 'reason'` from a
configured managed checkout. Set the Git author and committer for the push role.
To use an SSH identity different from the remote's normal one, set
`KNOWLEDGE_OWNER_SSH` for the review command. The initial sync uses the regular
Git remote credentials. The review push requires the destination to have the
exact parent of the approval or rejection.

Each SSH key has one role. The commit emails are checked after SSH authentication.

- An **agent** can add or edit facts and inbox proposals, and add cases. It can
  create a conflict branch for its enrolled host.
- An **approver** can push only to the configured branch. The hook reconstructs
  the exact proposal patch, skill decision, or rejection and checks the result.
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
