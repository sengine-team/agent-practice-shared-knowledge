---
kind: runbook
status: active
last_verified: 2026-12-02
---
# Roll out agent-knowledge

## Trigger

Use this runbook for the four-machine migration from the common repo. For a routine client or
plugin install, start with the [install manual](install.md). The steps below record the original
rollout and the checks still required before removal.

## Preconditions

Get the owner's approval for each step. Even the client steps change the links the shared rules
depend on. Finish the checks for all four machines before removing code from the common repo.

## Where the rollout stands

Release 0.1.4 is live on all four machines, and step 6 removed the old code from the common repo.
Steps 7 and 8 have not run.
Checked from omarchy-main on 2026-12-02 unless a line says otherwise.

- 0.1.4 is tag `v0.1.4` on branch `release/0.1`: 0.1.3 plus the seven common-repo commits made
  after the split. `main` has moved on to the 0.2.0 design, which no machine runs yet.
- On all four machines, `knowledge-sync`, `knowledge-review`, `knowledge-remember`, `knowledge-mcp`
  and `knowledge-owner-ssh` link into `~/.local/share/agent-knowledge/0.1.4`, the receipt reads
  0.1.4, `knowledge-sync` exits 0 and search works. The shared fact
  `agent-knowledge-four-host-client-links` records this.
- On omarchy-main, `knowledge-auto-approve` and `knowledge-nightly-review` and their timers now run
  from 0.1.4. No machine runs code from the common repo's `knowledge-sync/` any more.
- Claude and Codex plugins are 0.1.4 on all four machines. Codex asks once with `/hooks` for the
  changed hook: on omarchy-basement the installer said so on 2026-12-02. Grok has no plugin.
- Step 4: basement's `knowledge-semantic.service` runs from the 0.1.4 checkout. It ran from 0.1.0
  before.
- Step 3 ran for 0.1.4 on 2026-12-02 with the owner's touch. Basement's hooks match 0.1.4, the
  planned `authorized_keys` matches the live file, and the GitHub mirror's `core.sshCommand` was
  kept.
- Step 6 ran on 2026-12-02: the owner pushed ad143fd with `knowledge-owner-ssh`. It removed
  `knowledge-sync/`, `knowledge-server/`, `knowledge-semantic/` and eight knowledge test suites
  from the common repo. On all four machines `knowledge-sync` then exited 0, search worked and
  `~/.agents/common/knowledge-sync` was gone. Auto-approve ran cleanly afterwards. The common
  repo's `tests/test-knowledge-content.bash` still fails `agents_md_under_120_lines` (151 lines),
  as it did before the removal. The superseded worktree
  `/home/ntw/machine-configuration-common-agent-knowledge` is kept until step 9.
- Step 7: the proposal is not in `knowledge/inbox/`. Proposals are now approved automatically
  within 5 minutes, so finish every box in step 7 before submitting it.
- Step 8: none of the facts listed in [backfill.md](backfill.md) has a `project:` tag yet.
- Step 9: earlier release checkouts and the `~/knowledge-before-0.1.4` backups are kept on every
  machine.

Before step 6, run both checks above Step 6 again on all four machines.

## Steps

The examples below use the original rollout's version and paths. For a new checkout, follow the
[install manual’s release checkout instructions](install.md#preconditions) and use the selected tag
throughout.

## Before you start: make a release checkout

Needs owner approval: yes.

Never install from the working tree. Install from a release checkout of the tag `v<version>`. The
links, the timer and the semantic service all point into that checkout, so leave it in place.

For an offline release checkout on the machine with the source repository:

```bash
cd /mnt/work/projects/agent-practice-shared-knowledge
cat VERSION
git tag -l 'v*'
git worktree add ~/.local/share/agent-knowledge/0.1.0 v0.1.0
```

To install without GitHub access, make a bundle on omarchy-main, then copy and clone it on the
other machine:

```bash
git -C /mnt/work/projects/agent-practice-shared-knowledge bundle create /tmp/agent-knowledge-0.1.0.bundle v0.1.0
scp /tmp/agent-knowledge-0.1.0.bundle omarchy-basement:/tmp/
# On the other machine:
git clone --branch v0.1.0 /tmp/agent-knowledge-0.1.0.bundle ~/.local/share/agent-knowledge/0.1.0
```

Check: `git -C ~/.local/share/agent-knowledge/0.1.0 describe --tags` prints `v0.1.0`.

Undo: `git worktree remove ~/.local/share/agent-knowledge/0.1.0` on omarchy-main, or delete the
clone on another machine. Do this only if no link, unit or plugin points into it yet.

### Later releases

For the first release with typed fact scopes, pause fact writes while upgrading the
validator, semantic service, readers and all writers, including plugin bundles.
Older writers discard `scope:` when they update a fact. Resume writes after every
client can read and preserve the field. Existing `project:` facts need no migration.

Later releases follow the same pattern with the new version number. The old release checkout stays
until the new one is installed. Rerun only the steps for the folders the release changed:

| Folder the release changed | Steps to rerun |
| --- | --- |
| `knowledge-server/` | Step 3. Also step 2 if `knowledge-server/lib/` changed, because the installed `knowledge-remember` sources those libs, and step 5 if it changed, because the plugin bundles them |
| `knowledge-semantic/` | Step 4 |
| `knowledge-sync/` | Step 2, then step 5 |
| `knowledge-mcp/` | Step 2, then step 5 |
| `plugin/` or anything the plugin bundles | Step 5 |

The steps after a client change always include rebuilding the plugin. On each machine where you
rerun step 2, rebuild and reinstall the plugin from step 5 too. The plugin bundles its own copy of
`knowledge-remember`, so updating only one of the two leaves Claude Code and the command line on
different versions. The plugin's SessionStart hook warns on stderr when its version differs from
`~/.local/state/installed-components/knowledge-sync/version`.

## Step 1: Client installs can come before the server update

Machine: none. This step is a fact, not a command.

Basement's live push check already accepts a `project:` line in a fact. The test
`old_check_accepts_project` in `tests/test-knowledge-pre-receive.bash` runs the check as it was
before this work, from the baseline commit `b4b5d1e`, and passes. So the client can ship first.

Needs owner approval: yes, for the order.

Check: `bash tests/test-knowledge-pre-receive.bash` in the release checkout prints
`ok   - old_check_accepts_project`.

Undo: nothing to undo.

### Before step 2: confirm basement's live check is the baseline

Machine: omarchy-basement.

Needs owner approval: yes. The check only reads files, but run it before any install.

The test above proves only that a copy of the baseline check accepts `project:`. This check proves
that basement runs that same copy. In the release checkout on basement:

```bash
cd ~/.local/share/agent-knowledge/0.1.0
cmp /var/lib/knowledge-git/machine-configuration-common.git/hooks/fact-check.sh \
  <(git show b4b5d1e:knowledge-server/lib/fact-check.sh) && echo "live fact-check.sh is the baseline"
```

Check: it prints `live fact-check.sh is the baseline`. If `cmp` reports a difference, or cannot
read the live file, stop and ask the owner before step 2. A different live check may refuse
`project:` facts that the new client writes.

Undo: nothing to undo. The check changes nothing.

## Step 2: Install the links and the timer on each machine

Machines: omarchy-main, omarchy-basement, omarchy-legion-laptop, omarchy-asus-l203m. Do them one at
a time, and finish one before you start the next.

Needs owner approval: yes, for each machine.

Make the release checkout first. Then, on that machine:

Before the install, the commands save three things for the undo. They save each link's target in
`~/knowledge-links-before.txt`, one `NAME<tab>TARGET` line per command, with an empty target when
there was no link. They copy the hook files `~/.claude/settings.json`, `~/.codex/hooks.json` and
`~/.grok/hooks/knowledge-sync.json` into `~/knowledge-hooks-before`, each only if it exists, and
list the missing ones in `~/knowledge-hooks-before/absent`. They copy the install receipt to
`~/knowledge-sync-receipt-before`.

```bash
cd ~/.local/share/agent-knowledge/0.1.0
for c in knowledge-sync knowledge-review knowledge-remember knowledge-mcp; do
  printf '%s\t%s\n' "$c" "$(readlink ~/.local/bin/$c)"
done >~/knowledge-links-before.txt
rm -rf ~/knowledge-hooks-before
mkdir -p ~/knowledge-hooks-before
: >~/knowledge-hooks-before/absent
for f in .claude/settings.json .codex/hooks.json .grok/hooks/knowledge-sync.json; do
  if [ -e ~/"$f" ]; then
    (cd ~ && cp -a --parents "$f" ~/knowledge-hooks-before/)
  else
    printf '%s\n' "$f" >>~/knowledge-hooks-before/absent
  fi
done
receipt=~/.local/state/installed-components/knowledge-sync
rm -rf ~/knowledge-sync-receipt-before
if [ -d "$receipt" ]; then cp -a "$receipt" ~/knowledge-sync-receipt-before; fi
knowledge-sync/install.sh
```

`install.sh` uses `KNOWLEDGE_REPO`, else the current target of `~/.agents/common`. It exits 2 with a
message if neither exists. It links `knowledge-sync`, `knowledge-review`, `knowledge-remember` and
`knowledge-mcp` into `~/.local/bin`, rewrites the timer unit and the SessionStart hooks, and records
the commit and version in `~/.local/state/installed-components/knowledge-sync/`. The agent key
already exists, so there is no new key to commit. On a machine with Codex, approve the changed hook
once with `/hooks`: Codex asks to approve the changed hook once, because the hook command changed.

The SessionStart hook runs `knowledge-sync` detached and bounded, as
`setsid -f timeout 60 knowledge-sync`. A session never waits on the network, and the timer keeps the
facts fresh. `install.sh` checks for `jq git systemctl ssh-keygen flock setsid timeout` before it
writes anything. If a hook file is not valid JSON, it leaves that file alone, finishes the rest, and
exits 1 naming the file. Fix the file and rerun.

Check, on that machine:

```bash
readlink ~/.local/bin/knowledge-sync ~/.local/bin/knowledge-mcp
cat ~/.local/state/installed-components/knowledge-sync/version
systemctl --user list-timers knowledge-sync.timer
KNOWLEDGE_REPO="$(readlink -f ~/.agents/common)" knowledge-sync; echo "exit $?"
knowledge-remember search --all gpu | head -3
```

The links must point into `~/.local/share/agent-knowledge/0.1.0`. The version file must read
`0.1.0`. The timer must be listed. The sync must exit 0. The search must print facts.

Undo, while the common repo still has its old code. Run the parts in this order:

1. Uninstall the step 5 plugins on this machine, for each agent that has one. The plugin's
   `knowledge-mcp` link would otherwise point at nothing.
2. Restore the links from `~/knowledge-links-before.txt`. A line with no target had no link, so
   that link is removed.
3. Restore the hook files from `~/knowledge-hooks-before`, and remove the ones the install created.
4. Restore the install receipt, or remove it if there was none before.

```bash
claude plugin uninstall agent-knowledge@agent-knowledge-local
claude plugin marketplace remove agent-knowledge-local
codex plugin remove agent-knowledge@agent-knowledge-local
codex plugin marketplace remove agent-knowledge-local
while IFS=$'\t' read -r name target; do
  if [ -n "$target" ]; then ln -sfn "$target" ~/.local/bin/"$name"; else rm -f ~/.local/bin/"$name"; fi
done <~/knowledge-links-before.txt
for f in .claude/settings.json .codex/hooks.json .grok/hooks/knowledge-sync.json; do
  if [ -e ~/knowledge-hooks-before/"$f" ]; then cp -a ~/knowledge-hooks-before/"$f" ~/"$f"; fi
done
while IFS= read -r f; do rm -f ~/"$f"; done <~/knowledge-hooks-before/absent
receipt=~/.local/state/installed-components/knowledge-sync
rm -rf "$receipt"
if [ -d ~/knowledge-sync-receipt-before ]; then cp -a ~/knowledge-sync-receipt-before "$receipt"; fi
```

Skip the plugin lines for an agent that step 5 did not reach. A restored hook file loses any
change made to it after step 2, so compare it with the current file first if an agent may have
written to it since.

The timer unit calls `~/.local/bin/knowledge-sync`, so it needs no undo. After step 6 the old paths
are gone, so reinstall the previous release instead. The first release has no previous release: see
"Undo" in step 6.

### Before step 3: compare the planned server files with the live ones

Machine: omarchy-basement.

Needs owner approval: yes. The check only reads files and writes to a temp folder.

Step 3 rewrites `authorized_keys` and reads `server.conf`. This check builds the files the release
would write, without root and without touching the account, and compares them with the live ones.
`install-server.sh --root DIR --no-account` writes the same `authorized_keys` under `DIR`. The
live settings are the old copy in `~/machine-configuration-common/knowledge-server/server.conf`,
the one the installer reads today.

```bash
cd ~/.local/share/agent-knowledge/0.1.0
plan="$(mktemp -d)"
knowledge-server/install-server.sh --root "$plan" --no-account >/dev/null
live=/var/lib/knowledge-git/.ssh/authorized_keys
pkexec-queued cat "$live" | diff "$plan/var/lib/knowledge-git/.ssh/authorized_keys" - && echo "authorized_keys same"
diff knowledge-server/server.conf ~/machine-configuration-common/knowledge-server/server.conf && echo "server.conf same"
rm -rf "$plan"
```

The live `authorized_keys` belongs to the `knowledge-git` account, so the first comparison reads it
with `pkexec-queued cat`. Tell the owner that a password dialog will appear before you run it. The
`rm -rf` comes last, so a failed comparison leaves the planned files to inspect.

Check: both lines print `same`. Any difference stops the rollout until the owner decides. A
different key, option or setting here changes who can push.

Undo: nothing to undo. The check changes nothing live.

## Step 3: Update the push server hooks on basement

Machine: omarchy-basement.

Needs owner approval: yes. This changes the live hooks that every push passes through.

A polkit password dialog appears on basement's screen. Tell the owner before you run it. Use
`pkexec-queued`, never `sudo`.

```bash
cd ~/.local/share/agent-knowledge/0.1.0
pkexec-queued bash "$HOME/.local/share/agent-knowledge/0.1.0/knowledge-server/install-server.sh"
```

Give pkexec the absolute path. It runs the command from root's home, so a relative path is not found.
The installer keeps the repo's history and restores ownership, hooks and `authorized_keys`.

Check:

```bash
repo=/var/lib/knowledge-git/machine-configuration-common.git
for f in pre-receive post-receive; do cmp knowledge-server/hooks/$f $repo/hooks/$f && echo "$f same"; done
for f in fact-check.sh agent-paths.sh secret-scan.sh proposal.sh; do cmp knowledge-server/lib/$f $repo/hooks/$f && echo "$f same"; done
bash tests/test-knowledge-pre-receive.bash
knowledge-sync; echo "exit $?"
```

Every file must print `same`, the tests must pass and the sync must exit 0. If the dialog does not
appear, there is no polkit agent on that session. Stop and ask the owner. Do not fall back to sudo.

Undo: run the same installer from the old copy while the common repo still has it.

```bash
pkexec-queued bash "$HOME/machine-configuration-common/knowledge-server/install-server.sh"
```

## Step 4: Move the semantic service to the new code

Machine: omarchy-basement.

Needs owner approval: yes. This restarts the service that `knowledge-remember search` asks first.

`knowledge-semantic/deploy/install.sh` used to read the code and the facts from one place, basement's
common checkout. After the move they are two places, and you must say so.

- The code is the release checkout that holds the script. The script builds its virtual environment
  from that checkout's `knowledge-semantic/` project into
  `~/.local/share/knowledge-semantic/venv`. The environment installs the project in place, so keep
  the release checkout while the service runs.
- The facts are the common repo's checkout. The script reads them from `--repo`, which defaults to
  the target of `~/.agents/common`. It stops with a message if that is not a git checkout, so the
  service cannot start with an empty index. The command below passes it anyway, to be explicit.

```bash
cd ~/.local/share/agent-knowledge/0.1.0
knowledge-semantic/deploy/install.sh --repo "$(readlink -f ~/.agents/common)"
```

Check:

```bash
systemctl --user is-active knowledge-semantic.service
systemctl --user cat knowledge-semantic.service | grep ExecStart
KNOWLEDGE_SEMANTIC_MIN=0.45 knowledge-remember search graphics card memory | head -3
```

The service must be `active`. `ExecStart` must show `--repo` set to the common checkout and the
venv under `~/.local/share/knowledge-semantic`. The search must print the GPU fact. Run the search
from another machine too, to confirm it answers over Tailscale.

Undo, while the common repo still has its old code:

```bash
bash ~/machine-configuration-common/knowledge-semantic/deploy/install.sh \
  --repo ~/machine-configuration-common
```

## Step 5: Install the plugin

Machines: each one that runs Claude Code or Codex. Do step 2 on that machine first, because the
Codex manifest starts the server through `~/.local/bin/knowledge-mcp`.

Needs owner approval: yes, for each machine and each agent.

Build in the release checkout, as the user who will run the agents. The build writes the Codex
manifest with the absolute `$HOME/.local/bin/knowledge-mcp` for that user.

```bash
cd ~/.local/share/agent-knowledge/0.1.0
scripts/build-plugin
```

It prints `~/.local/share/agent-knowledge/0.1.0/dist/0.1.0`. Keep that folder.

Claude Code:

```bash
claude plugin marketplace add ~/.local/share/agent-knowledge/0.1.0/dist/0.1.0/claude
claude plugin install agent-knowledge@agent-knowledge-local
```

Check: `claude plugin list` shows `agent-knowledge`. In a new session, `/mcp` lists `knowledge`, and a
session in a project with tagged facts starts with their list.

Undo:

```bash
claude plugin uninstall agent-knowledge@agent-knowledge-local
claude plugin marketplace remove agent-knowledge-local
```

Codex:

```bash
codex plugin marketplace add ~/.local/share/agent-knowledge/0.1.0/dist/0.1.0/codex
codex plugin add agent-knowledge@agent-knowledge-local
```

Then open Codex, run `/hooks` and approve the new agent-knowledge SessionStart hook once. Codex
does not run a new hook until you do.

Check: `/mcp` lists `knowledge` as running. If it does not start, run
`~/.local/bin/knowledge-mcp </dev/null; echo $?` and expect exit 0.

The Codex SessionStart hook check needs a tagged fact, so it waits for the sequence before step 7.

Undo:

```bash
codex plugin remove agent-knowledge@agent-knowledge-local
codex plugin marketplace remove agent-knowledge-local
```

Grok: see [grok-support.md](grok-support.md). It installs from the Claude tree with
`grok plugin install <path> --trust`. That was not tried live, so treat it as unverified.

### Before step 6: ship the install-agent-instructions alert fix

Machines: omarchy-main, omarchy-basement, omarchy-legion-laptop, omarchy-asus-l203m.

Needs owner approval: yes, for the merge and for each machine.

`install-agent-instructions` raises its alerts with `knowledge-sync/lib/alert.sh`, and it looked
for that file only in the common repo. Step 6 deletes it there, so after step 6 an unattended run
would print its alert to a stderr that nobody reads. The fix looks first beside the
`knowledge-sync` on `PATH`, which is `../lib/alert.sh` in the release checkout, then in the old
place, then falls back to stderr.

The fix sits uncommitted in the worktree
`/mnt/work/projects/.agent-knowledge-alert/machine-configuration-omarchy-main`, on the local branch
`work/agent-knowledge-alert` of machine-configuration-omarchy-main. It changes
`agents/install-agent-instructions.sh`, `agents/README.md` and
`tests/test-install-agent-instructions.bash`.

On omarchy-main, `~/.local/bin/install-agent-instructions` links to the script in the main checkout
`/mnt/work/projects/machine-configuration-omarchy-main`, so merging the branch there ships it. That
checkout's `master` holds other uncommitted work. Never stash, commit or touch that work. The
merge is a fast-forward only:

```bash
cd /mnt/work/projects/.agent-knowledge-alert/machine-configuration-omarchy-main
bash tests/test-install-agent-instructions.bash
git add agents/install-agent-instructions.sh agents/README.md tests/test-install-agent-instructions.bash
git commit -m 'install-agent-instructions: find alert.sh beside the installed knowledge-sync'
cd /mnt/work/projects/machine-configuration-omarchy-main
git status --short
git merge --ff-only work/agent-knowledge-alert
```

If `git merge --ff-only` is refused because `master` has moved, rebase the branch onto `master` in
the worktree, rerun the test there, then try the merge again:

```bash
cd /mnt/work/projects/.agent-knowledge-alert/machine-configuration-omarchy-main
git rebase master work/agent-knowledge-alert
bash tests/test-install-agent-instructions.bash
cd /mnt/work/projects/machine-configuration-omarchy-main
git merge --ff-only work/agent-knowledge-alert
```

If the merge stops because it would overwrite one of the uncommitted files, stop and ask the owner.

How the other three machines get `install-agent-instructions` is unverified. The repo's
`agents/README.md`, under "Other machines", says each machine's repo keeps its own copy of
`agents/`, the laptop is still to do, and basement is not set up. Only a test comment mentions a
plain copy in `~/.local/bin`. So on each machine, this command decides what to do:

```bash
ls -l "$(command -v install-agent-instructions)"
```

- A symlink into a machine repo, such as `machine-configuration-omarchy-legion-laptop`: apply the
  same change in that repo's copy of `agents/install-agent-instructions.sh`, with its test, and
  commit it there with the owner's approval. Never overwrite the link.
- A plain file: replace it with the new script, as below. Only a plain file is replaced.
- No such command: knowledge-sync never runs it on that machine, so there is nothing to ship.

```bash
# On omarchy-main, for each machine with a plain file, here omarchy-basement:
scp /mnt/work/projects/machine-configuration-omarchy-main/agents/install-agent-instructions.sh \
  omarchy-basement:/tmp/install-agent-instructions.new
# On that machine:
if [ -f ~/.local/bin/install-agent-instructions ] && [ ! -L ~/.local/bin/install-agent-instructions ]; then
  cp -a ~/.local/bin/install-agent-instructions ~/.local/bin/install-agent-instructions.before-alert-fix
  install -m 0755 /tmp/install-agent-instructions.new ~/.local/bin/install-agent-instructions
else
  echo "not a plain file: apply the change in the repo it links to"
fi
```

Check, on each machine that has the command:

```bash
grep -c alert_lib "$(readlink -f "$(command -v install-agent-instructions)")"
install-agent-instructions --check; echo "exit $?"
```

The count must be 2 or more, and `--check` must exit as it did before the change. On omarchy-main,
the test above must print `all passed`.

Undo: on omarchy-main, `git revert` the merge commit in the main checkout, as the owner. On a
machine with a plain file, move `~/.local/bin/install-agent-instructions.before-alert-fix` back over
`~/.local/bin/install-agent-instructions`. On a machine whose command links into its own repo,
revert the commit there.

### Before step 6: check every machine

Machines: omarchy-main, omarchy-basement, omarchy-legion-laptop, omarchy-asus-l203m.

Needs owner approval: yes. The checks only read files.

Run this on each of the four machines. Step 6 waits until all four pass.

```bash
readlink -f ~/.local/bin/knowledge-sync
cat ~/.local/state/installed-components/knowledge-sync/version
lib="$(dirname "$(readlink -f "$(command -v knowledge-sync)")")/../lib/alert.sh"
test -f "$lib" && echo "alert.sh found: $lib"
if iai="$(command -v install-agent-instructions)"; then
  grep -c alert_lib "$(readlink -f "$iai")"
else
  echo "no install-agent-instructions: exempt"
fi
pass=1
for c in knowledge-sync knowledge-remember knowledge-review knowledge-mcp; do
  case "$(readlink -f ~/.local/bin/$c)" in
    "$HOME"/.local/share/agent-knowledge/*) ;;
    *) echo "FAIL: $c does not resolve under ~/.local/share/agent-knowledge/"; pass=0 ;;
  esac
done
if [ "$(hostname)" = omarchy-basement ]; then
  # Basement also runs the semantic service and the push server.
  if unit="$(systemctl --user cat knowledge-semantic.service)"; then
    if grep -q 'machine-configuration-common/knowledge-semantic' <<<"$unit"; then
      echo "FAIL: knowledge-semantic.service still points into the common repo"; pass=0
    fi
  else
    echo "FAIL: cannot read knowledge-semantic.service"; pass=0
  fi
  cd ~/.local/share/agent-knowledge/0.1.0
  repo=/var/lib/knowledge-git/machine-configuration-common.git
  for f in pre-receive post-receive; do cmp knowledge-server/hooks/$f $repo/hooks/$f || pass=0; done
  for f in fact-check.sh agent-paths.sh secret-scan.sh proposal.sh; do cmp knowledge-server/lib/$f $repo/hooks/$f || pass=0; done
fi
if [ "$pass" -eq 1 ]; then echo "step 6 check: pass"; else echo "step 6 check: FAIL"; fi
```

- All four machines must print `step 6 check: pass`. Each of the four links must resolve under
  `~/.local/share/agent-knowledge/`. On basement, the semantic unit must not point into the common
  repo, and the step 3 `cmp` loop must pass.
- The first `readlink` must point into `~/.local/share/agent-knowledge/`.
- The version file must read `0.1.0`.
- `alert.sh` must be found in the release checkout, and the `grep` count must be 2 or more. Then
  install-agent-instructions finds `alert.sh` through the new lookup.
- A machine without `install-agent-instructions` prints `exempt` and passes this line, because
  knowledge-sync never runs it there.

The text check is the best available. `install-agent-instructions` has no dry run that reaches the
alert: its only read-only option, `--check`, never raises one.

A machine that was off during step 6 picks up the removal at its next sync. If it passed this check
before, nothing breaks. If it did not, for example because it was restored from a backup, its links
still point into the common repo, and the sync deletes what they point at. Recover on that machine:
copy the bundle over and create the release checkout from it, as in "Before you start", then run
`knowledge-sync/install.sh` from that checkout. `install.sh` needs only the release checkout and
the facts checkout, not the old code. Then run this check again.

## Step 6: Push the common repo's removal commit

Machine: omarchy-main. The commit is prepared and uncommitted, in the worktree
`/home/ntw/machine-configuration-common-agent-knowledge` on the local branch
`work/agent-knowledge-move`.

Needs owner approval: yes. Only the owner pushes it, with the owner key, from that worktree.

Do not start until steps 2 to 5 and both checks above have passed on all four machines. The commit
removes the old code from the common repo, and the next sync on each machine deletes it from the
live checkout. Any link that still points there then breaks.

Agents push facts constantly, and the server refuses a non-fast-forward main. So the commit is
rebased onto the latest `origin/main` right before the push:

```bash
cd /home/ntw/machine-configuration-common-agent-knowledge
git status --short
git add -A
git commit -m 'Move the knowledge code to the agent-knowledge repo'
git fetch origin
git rebase origin/main
git log -1 --format='%ae %ce'
git diff --stat origin/main
bash tests/test-knowledge-content.bash
GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push origin HEAD:main
```

Check each line before you run the next:

- `git log -1 --format='%ae %ce'` prints `7564298+ntwest@users.noreply.github.com` twice.
- `git diff --stat origin/main` lists only the intended files:
  - the removed `knowledge-semantic/`, including `knowledge-semantic/tests/`, `knowledge-server/`
    and `knowledge-sync/`
  - the six removed test suites `tests/test-knowledge-install-server.bash`,
    `tests/test-knowledge-pre-receive.bash`, `tests/test-knowledge-remember.bash`,
    `tests/test-knowledge-review.bash`, `tests/test-knowledge-sync-install.bash` and
    `tests/test-knowledge-sync.bash`
  - the edits to `agents/trim-mapping.md`, `knowledge/README.md` and
    `tests/test-knowledge-content.bash`
  - the historical note at the top of
    `docs/superpowers/plans/2026-10-29-cross-machine-consistency.md`
- `bash tests/test-knowledge-content.bash` prints `all passed`.

If `%ae %ce` shows another address, set the owner identity for the amend, then check and rebase
again:

```bash
git -c user.name=ntwest -c user.email=7564298+ntwest@users.noreply.github.com commit --amend --reset-author --no-edit
git log -1 --format='%ae %ce'
git fetch origin
git -c user.name=ntwest -c user.email=7564298+ntwest@users.noreply.github.com rebase origin/main
git log -1 --format='%ae %ce'
```

The rebase sets the committer again, so it gets the same identity, and the second check must show
the owner address twice too.

If the rebase stops on a conflict, run `git rebase --abort` and ask the owner. If the push is
refused because `main` moved again, repeat from `git fetch origin`.

Check, on every machine after its next sync: `knowledge-sync; echo $?` exits 0,
`knowledge-remember search --all gpu` still works, and
`ls ~/.agents/common/knowledge-sync` reports no such folder.

Undo: revert the commit in the same worktree and push the revert with the owner key. The first
release has no previous release to reinstall. The way back is to revert and push the step 6 commit,
then rerun the old installers from the restored checkout on each machine: `knowledge-sync/install.sh`
from `~/machine-configuration-common` after its next sync, and on basement the old
`knowledge-server/install-server.sh` and `knowledge-semantic/deploy/install.sh`, as in steps 3 and 4.

```bash
git revert HEAD
GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push origin HEAD:main
```

### Before step 7: submit the AGENTS.md proposal

Machine: omarchy-main.

Needs owner approval: yes. This sends the proposal to the owner's review queue.

The proposal's sections are in `docs/proposal/agents-md-knowledge-skill.md`, and its new case is
`docs/proposal/knowledge-project-scope.md`. The case works in `/mnt/work/projects/docgraph-mcp`, a
git repo, and uses the fact `docgraph-native-install-0-11-2-2026-11-08`. Run the sequence in this
order, and stop at the first failure:

1. Put the case in the common repo, because `knowledge-remember propose` refuses a case that is not
   there yet. In the live checkout `~/.agents/common`, copy the case, commit only that file with the
   identity the checkout already has, and push it with knowledge-sync. The commit holds the sync
   lock, so the timer cannot run in between.
2. Tag just the case's fact with the `retag` helper from step 8. Define the helper first. Step 8
   tags the rest.
3. Re-run both cases live: `agents/cases/knowledge-project-scope.md` from
   `/mnt/work/projects/docgraph-mcp`, and `agents/cases/vault-writer-as-codex.md`.
4. Check the Codex SessionStart hook. Other machines see the tag after their next sync, so run
   this on omarchy-main. Start a Codex session in `/mnt/work/projects/docgraph-mcp` and confirm
   the fact list appears at the start. If it does not, Codex may not set `CLAUDE_PLUGIN_ROOT` for
   plugin hooks, and the hook needs it to find the plugin's files. Stop and tell the owner. The
   owner decides how to supply the path; do not guess an environment variable in code.
5. Write both results into the proposal's `## Case results`, replacing the "to be re-run" lines,
   and commit that file in agent-knowledge.
6. Check that no "to be re-run" text is left, then submit.

```bash
cd ~/.agents/common
git status --short
cp /mnt/work/projects/agent-practice-shared-knowledge/docs/proposal/knowledge-project-scope.md agents/cases/knowledge-project-scope.md
flock -w 30 "$(git rev-parse --git-dir)/knowledge.lock" bash -c 'git add -- "$1" && git commit -q -m "$2" -- "$1"' _ \
  agents/cases/knowledge-project-scope.md 'agents/cases: add knowledge-project-scope'
knowledge-sync; echo "exit $?"
# Define retag from step 8 in this shell, then:
retag docgraph-native-install-0-11-2-2026-11-08 docgraph-mcp
(cd /mnt/work/projects/docgraph-mcp && knowledge-remember index --project docgraph-mcp)
# Re-run both cases live, then write the results into the proposal and commit it.
cd /mnt/work/projects/agent-practice-shared-knowledge
! grep -q 'to be re-run' docs/proposal/agents-md-knowledge-skill.md &&
  KNOWLEDGE_WRITER=agent:claude knowledge-remember propose agents-md-knowledge-skill --target agents/AGENTS.md --case agents/cases/knowledge-project-scope.md --case agents/cases/vault-writer-as-codex.md --session '<harness and id>' <docs/proposal/agents-md-knowledge-skill.md
```

`git status --short` must print nothing before the copy. Replace `<harness and id>` with the
harness and session id of the agent that submits it, such as `claude-code 896b49dc`. The sync
must exit 0. The `index` line must list the fact as
`docgraph-native-install-0-11-2-2026-11-08 [docgraph-mcp]: ...`. The `grep` check prints nothing
and must succeed. If it fails, the proposal still has "to be re-run" text, and `&&` keeps
`propose` from running.

Check: `knowledge-review list` shows the id `<YYYYMMDD>-omarchy-main-agents-md-knowledge-skill`.

Undo: the owner rejects it with `knowledge-review reject <id> <reason>`. The case file can stay;
agents may add cases but not remove them. The tag on the case's fact can stay too, because step 8
adds it anyway.

## Step 7: Approve the AGENTS.md proposal

Machine: omarchy-main, with the owner key.

Needs owner approval: yes. This changes the rules every agent loads.

The proposal targets `agents/AGENTS.md`. It shortens the "Shared knowledge" section and points to
the `using-knowledge` skill.

Approve only when every box is ticked:

- [ ] Step 2 passes on all four machines.
- [ ] Step 5 passes on all four machines, for every agent installed there, because the new
  AGENTS.md text sends agents to the skill.
- [ ] The `using-knowledge` skill loads in Claude, in Codex and in Grok, or the owner explicitly
  accepts that Grok does not have it. If Grok cannot load it, the owner either keeps the inline fact
  and propose how-to in `agents/AGENTS.md`, or waits.
- [ ] Both cases are re-run live, `agents/cases/knowledge-project-scope.md` and
  `agents/cases/vault-writer-as-codex.md`, and their results are written into the proposal's
  `## Case results`.

```bash
knowledge-review list
knowledge-review approve <id>
```

Check: the next sync on each machine regenerates `~/.agents/AGENTS.md`. Run
`grep -c using-knowledge ~/.agents/AGENTS.md` and expect 1 or more.

Undo: `knowledge-review` has no unapprove. Revert the approval commit in a worktree and push it
with the owner key, as in step 6.

## Step 8: Backfill project tags

Machine: omarchy-main.

Needs owner approval: yes, for each tag.

[backfill.md](backfill.md) lists each fact that looks project-specific, the `project:` value
proposed for it and why. Apply tags only after the step 3 check has passed, so the server accepts
them. Define this helper once in your shell. It keeps each fact's body, `machine:` and `source:`, so a
backfill on omarchy-main does not relabel a fact checked on another machine:

```bash
# retag SLUG project-name|--no-project: rewrite one fact with its body, machine and source kept.
retag() {
  local slug="$1" tag="$2" text machine source body args
  text="$(knowledge-remember show "$slug")" || return
  fm() { # fm KEY: the value of a frontmatter line
    awk -v k="$1" 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit }
      f && index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }' <<<"$text"
  }
  machine="$(fm machine)" source="$(fm source)"
  body="$(awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { f = 0; next } !f' <<<"$text")"
  args=(--update --machine "$machine")
  [ -z "$source" ] || args+=(--source "$source")
  if [ "$tag" = --no-project ]; then args+=(--no-project); else args+=(--project "$tag"); fi
  knowledge-remember fact "$slug" "${args[@]}" <<<"$body"
}
```

Then tag one fact at a time:

```bash
retag pdomain-pgdp-corpus-layout pdomain-data
```

`checked` still becomes today, so recheck each fact before you tag it. `writer` becomes the agent
that runs the command.

`/mnt/work/projects/pdomain-data` is not a git repo, so no search or hook run from inside it gets a
project. Name the project instead.

Check, from any folder:

```bash
knowledge-remember search --project pdomain-data pgdp corpus
knowledge-remember index --project pdomain-data
```

The `index` output lists the fact as `pdomain-pgdp-corpus-layout [pdomain-data]: ...`, and the
`search` output ranks it first.

Undo: run the same helper with `--no-project`. It keeps the body, machine and source too.

```bash
retag pdomain-pgdp-corpus-layout --no-project
```

## Step 9: Remove nothing until each check passes

Needs owner approval: yes, for any removal.

Remove nothing during the steps above. In particular keep these until the whole rollout has run for
a few days without a failed sync:

- The old checkout `~/machine-configuration-common` on every machine. It is the live facts
  checkout, not leftover code, and is not removed at all.
- Earlier release checkouts under `~/.local/share/agent-knowledge/`.
- The `~/knowledge-links-before.txt` files and the `~/knowledge-hooks-before` and
  `~/knowledge-sync-receipt-before` folders from step 2.

Check: on every machine, `knowledge-sync` exits 0, the timer is listed, the plugins load, and
`knowledge-remember search` answers from the semantic service.

Undo: nothing was removed, so nothing to restore.

## Verification

Use each step's check on the named machine. Before removing code, also run the
[four-machine checks before step 6](#before-step-6-check-every-machine).

## Rollback

Follow the undo instructions in the step that failed. Keep the previous release checkouts, saved
links, hook files and receipts listed in [step 9](#step-9-remove-nothing-until-each-check-passes).
