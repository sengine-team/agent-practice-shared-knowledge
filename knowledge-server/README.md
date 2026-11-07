# Knowledge git server on omarchy-basement

The knowledge repo's server is a bare repo on omarchy-basement. Every machine syncs with it, and it
mirrors itself to the private GitHub repo `ntwest/machine-configuration-common` after each push to
`main` or `conflict/*`.

- Repo: `knowledge-git@100.91.221.97:machine-configuration-common.git`, at
  `/var/lib/knowledge-git/machine-configuration-common.git`.
- Account: `knowledge-git` (uid 950), login shell `/usr/bin/git-shell`. `authorized_keys` pins every
  key to `knowledge-shell` with its role and host.
- sshd: [`sshd/21-knowledge-git.conf`](sshd/21-knowledge-git.conf), installed as
  `/etc/ssh/sshd_config.d/21-knowledge-git.conf`.
- Settings: [`server.conf`](server.conf). Keys: [`keys/`](keys/README.md).

## What the hook refuses

`hooks/pre-receive` checks every commit pushed to `main` or a conflict branch. It refuses an agent
change outside the agent paths, an invalid fact, and, for agents and the owner alike, any added or
changed text file that matches a credential pattern in [`lib/secret-scan.sh`](lib/secret-scan.sh).
The refusal names the file, the line and the kind of secret, never the matched text.

The approver key may push only to `main`, and only commits titled `Approve <id>` or `Reject <id>`.
For each one the hook rebuilds the expected tree from the commit's parent: it removes the inbox
proposal and applies exactly that proposal's diff, adds its `## Decision` file for a `skill:`
target, or adds `knowledge/rejected/<id>.md` holding the unchanged proposal and a `## Rejected`
section. Any other difference is refused. The proposal is read with
[`lib/proposal.sh`](lib/proposal.sh), the same code `knowledge-review` uses.

This trades a touch for convenience: an agent running as the owner on omarchy-main can use the
approver key, so it could approve a proposal it wrote. It cannot push anything else with it.

## Change the server

Commit the change here, then from omarchy-main copy `knowledge-server/` to basement and rerun the
installer as root. The rerun keeps the repo's history and puts back ownership, hooks and
`authorized_keys`:

```bash
ssh omarchy-basement 'rm -rf ~/.cache/knowledge-server-install/knowledge-server && mkdir -p ~/.cache/knowledge-server-install'
git -C /mnt/work/projects/machine-configuration-common archive main knowledge-server |
  ssh omarchy-basement 'tar -x -C ~/.cache/knowledge-server-install'
ssh root@omarchy-basement 'bash /home/ntw/.cache/knowledge-server-install/knowledge-server/install-server.sh'
```

A change to the sshd drop-in is copied to `/etc/ssh/sshd_config.d/` and checked with `sshd -t`
before `systemctl reload sshd`.

## Deployment record, 2026-10-30

Run from omarchy-main over `ssh root@omarchy-basement`.

1. The GitHub repo `ntwest/machine-configuration-common` already existed, private, with only `main`
   at `fded2fb`.
2. Ran `install-server.sh` as root. It created the account, the bare repo, the hooks and
   `authorized_keys` with the owner key only.
3. Created the mirror deploy key `/var/lib/knowledge-git/mirror-key/id_ed25519` as `knowledge-git`.
   Added it to the GitHub repo as the write-access deploy key "knowledge-git mirror on
   omarchy-basement". Wrote `mirror-key/known_hosts` from `ssh-keyscan github.com` after checking
   GitHub's published ed25519 fingerprint `SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`.
4. Set `core.sshCommand` and `remote.mirror.url` with `git config --file` in the repo config.
5. The first owner push was refused: `AllowUsers` in basement's sshd did not list `knowledge-git`.
   Installed `21-knowledge-git.conf`, checked it with `sshd -t`, and reloaded sshd.
6. The second push was rejected by the hook, which checked `knowledge/facts/.gitkeep` as a fact.
   Fixed in commit `9009180` and redeployed the hooks.
7. Pointed the omarchy-main checkout's `origin` at basement and pushed `main` (`8c4e1d6`) with the
   owner key.

Checks after the push:

- basement `main`, GitHub `main` and omarchy-main's `main` were all `8c4e1d6`.
- `mirror.log` did not exist, so the mirror push had not failed.
- `ssh -tt knowledge-git@100.91.221.97` got "PTY allocation request failed", and sshd's log shows
  the session closed at once.
- sshd on basement reports `UsePAM yes`, so the account's locked password does not block key logins.

## Agent keys and sshd

basement's sshd accepts only security keys (`sk-*`), with three exceptions that also accept
`ssh-ed25519`: `root` and `ntw` from omarchy-main only (`15-jellyfin-backup-key.conf`,
`16-vault-systemd-dashboard.conf`), and `knowledge-git` from the four machines (owner decision,
2026-10-30). Each machine's agent key is a
passphrase-less `ssh-ed25519` file, because the sync timer runs unattended. Such a key works only
from the four Tailscale addresses, reaches only this repo through `knowledge-shell`, gets no
terminal, and the hook limits it to facts, inbox proposals and new cases. The owner key in
`keys/owner.pub` stays a security key.

## Onboarding

### omarchy-main, 2026-10-30

- The sync checkout is a separate clone at `~/machine-configuration-common`, linked at
  `~/.agents/common`. The development checkout at `/mnt/work/projects/machine-configuration-common`
  had another session's uncommitted work, which stops sync, so sync never uses it. Its `origin`
  also points at basement, for owner pushes.
- `knowledge-sync/install.sh` installed the timer and the session hook and created the agent key
  `~/.ssh/id_ed25519_knowledge_omarchy-main`, committed as `keys/omarchy-main.pub`. The server was
  rerun to add it. The first timer run, before the rerun, could not reach origin; every run since
  has exited 0.
- Merge review: `~/.grok/AGENTS.md` differed from the shared file only in an older copy of the
  image-pipelines managed block, so it held no unique rule.
- `install-agent-instructions --replace` moved the old files aside as
  `~/.agents/AGENTS.md.bak.20261030-055539` and `~/.grok/AGENTS.md.bak.20261030-055539`.
  `~/.local/bin/install-agent-instructions` links to main's config repo.
- `install-agent-instructions --check` passed. Fresh Claude Code, Codex and Grok sessions each
  quoted the `knowledge/facts/` rule from the new file.

### omarchy-legion-laptop, 2026-10-30

- `~/machine-configuration-common` held a 40 KB non-git copy of herdr launcher files and
  `deployment/managed-install.sh` from 2026-10-22, which nothing installed referred to. It was moved
  to `~/machine-configuration-common.pre-sync-20261030`, and the repo was cloned in its place from a
  bundle of main's clone, with `origin` at basement. basement's host key was copied from main's
  `known_hosts`.
- `knowledge-sync/install.sh` created the agent key, committed as `keys/omarchy-legion-laptop.pub`;
  the server was rerun, and the first sync exited 0.
- Merge review: `~/.codex/AGENTS.md` held only Collie's walky-talky block, no owner rule. After the
  install links that file, `collie skill status` refuses Codex as on main, so the block does not
  return. The owner's one Legion rule, keep the NVIDIA GPU suspended unless gaming or ML, went into
  `agents/machines/omarchy-legion-laptop.md`.
- `install-agent-instructions` was copied to `~/.local/bin` and run with `--replace`; it moved
  `~/.codex/AGENTS.md` to `~/.codex/AGENTS.md.bak.20261030-060812` and linked Claude, Codex and Grok.
  `--check` passed. The assembled file has no managed blocks: the shared-devtools plugins have not
  written any on the Legion.
- A fresh Claude Code session quoted the GPU rule. Codex and Grok could not answer: neither is
  logged in on the Legion (Codex: 401 Unauthorized; Grok: no API key).

### omarchy-asus-l203m, 2026-11-07

- The ASUS had no checkout, no knowledge-sync and an `~/.agents/AGENTS.md` from 2026-10-27 that was
  byte for byte main's pre-sync copy, `~/.agents/AGENTS.md.bak.20261030-055539`, so it held no rule
  of its own.
- Cloned to `~/machine-configuration-common` from a bundle of main's clone, with `origin` at
  basement and `main` tracking `origin/main`; basement's host key was copied from main's
  `known_hosts`. Its Tailscale address, 100.109.243.118, was already in `sshd/21-knowledge-git.conf`.
- `knowledge-sync/install.sh` created the agent key, committed as `keys/omarchy-asus-l203m.pub`; the
  server was rerun as root from main, which also installed `lib/secret-scan.sh`, and the first sync
  exited 0 at `6577a6d`.
- `install-agent-instructions` was copied to `~/.local/bin` and run with `--replace`; `--check`
  passed. `knowledge-remember search` works there.
- After the server rerun, an agent-key push of a fact holding a fake GitHub token was refused by the
  secret scan, and `main` stayed at `6577a6d`.

### omarchy-basement, 2026-10-30

- Cloned from a bundle of main's clone, with `origin` at basement itself; basement's host key was
  copied from main's `known_hosts`. `knowledge-sync/install.sh` created the agent key, committed
  as `keys/omarchy-basement.pub`; the server was rerun, and the first sync exited 0.
- Merge review: `~/.claude/CLAUDE.md` was a 15-line older copy of the shared root-commands rule
  with plain `pkexec`, no unique rule. There was no `~/.codex/`, `~/.grok/AGENTS.md` or
  `~/.agents/AGENTS.md`.
- `install-agent-instructions` was copied to `~/.local/bin` and run with `--replace`; it moved
  `~/.claude/CLAUDE.md` to `~/.claude/CLAUDE.md.bak.20261030-215826` and linked Claude and Grok.
  Codex is not installed, so it was skipped. `--check` passed, and the assembled file ends with the
  `# omarchy-basement` machine file.
- No harness could quote the file: Claude Code's login on basement has expired ("OAuth session
  expired").

### omarchy-asus-l203m

Not onboarded yet: offline on Tailscale since about 16:00 on 2026-10-30.
