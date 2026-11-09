# Roll out agent-knowledge

The rollout moves the four machines from the code in the common repo to the code in this repo, one
checked step at a time. Nothing is removed until every check passes.

Every step below needs the owner's approval before it runs. That includes the steps that only
install files in the owner's home, because they change the links the shared rules depend on. Each
step names its machine, its command, its check and its undo.

## Before you start: make a release checkout

Needs owner approval: yes.

Never install from the working tree. Install from a release checkout of the tag `v<version>`. The
links, the timer and the semantic service all point into that checkout, so leave it in place.

On omarchy-main, which holds the repo:

```bash
cd /mnt/work/projects/agent-knowledge
cat VERSION
git tag -l 'v*'
git worktree add ~/.local/share/agent-knowledge/0.1.0 v0.1.0
```

On another machine, the owner copies a bundle over. Make it on omarchy-main, then clone it there:

```bash
git -C /mnt/work/projects/agent-knowledge bundle create /tmp/agent-knowledge-0.1.0.bundle v0.1.0
scp /tmp/agent-knowledge-0.1.0.bundle omarchy-basement:/tmp/
# On the other machine:
git clone --branch v0.1.0 /tmp/agent-knowledge-0.1.0.bundle ~/.local/share/agent-knowledge/0.1.0
```

Check: `git -C ~/.local/share/agent-knowledge/0.1.0 describe --tags` prints `v0.1.0`.

Undo: `git worktree remove ~/.local/share/agent-knowledge/0.1.0` on omarchy-main, or delete the
clone on another machine. Do this only if no link, unit or plugin points into it yet.

Later releases follow the same pattern with the new version number. The old release checkout stays
until the new one is installed. For each later release, rerun step 2 to move the links to the new
checkout, and on the same machine rebuild and reinstall the plugin from step 5. The plugin bundles
its own copy of `knowledge-remember`, so updating only one of the two leaves Claude Code and the
command line on different versions.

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

```bash
cd ~/.local/share/agent-knowledge/0.1.0
readlink ~/.local/bin/knowledge-sync ~/.local/bin/knowledge-review ~/.local/bin/knowledge-remember > ~/knowledge-links-before.txt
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
once with `/hooks`.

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

Undo, while the common repo still has its old code: point the three links back at the common repo
and drop the new one.

```bash
common="$(readlink -f ~/.agents/common)"
for c in knowledge-sync knowledge-review knowledge-remember; do
  ln -sfn "$common/knowledge-sync/bin/$c" ~/.local/bin/$c
done
rm -f ~/.local/bin/knowledge-mcp
receipt=~/.local/state/installed-components/knowledge-sync
rm -rf "$receipt"
if [ -d ~/knowledge-sync-receipt-before ]; then cp -a ~/knowledge-sync-receipt-before "$receipt"; fi
```

The undo also puts back the install receipt in `~/.local/state/installed-components/knowledge-sync`,
or removes it if there was none before.

The timer unit calls `~/.local/bin/knowledge-sync`, so it needs no undo. After step 6 the old paths
are gone, so reinstall the previous release instead.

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

Undo:

```bash
codex plugin remove agent-knowledge@agent-knowledge-local
codex plugin marketplace remove agent-knowledge-local
```

Grok: see [grok-support.md](grok-support.md). It installs from the Claude tree with
`grok plugin install <path> --trust`. That was not tried live, so treat it as unverified.

## Step 6: Push the common repo's removal commit

Machine: omarchy-main. The commit is prepared and uncommitted, in the worktree
`/home/ntw/machine-configuration-common-agent-knowledge` on the local branch
`work/agent-knowledge-move`.

Needs owner approval: yes. Only the owner pushes it, with the owner key, from that worktree.

Do not start until steps 2 to 5 have passed on all four machines. The commit removes the old code
from the common repo, and the next sync on each machine deletes it from the live checkout. Any link
that still points there then breaks.

```bash
cd /home/ntw/machine-configuration-common-agent-knowledge
git status --short
git commit
GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push origin HEAD:main
```

Check, on every machine after its next sync: `knowledge-sync; echo $?` exits 0,
`knowledge-remember search --all gpu` still works, and
`ls ~/.agents/common/knowledge-sync` reports no such folder.

Undo: revert the commit in the same worktree and push the revert with the owner key.

```bash
git revert HEAD
GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push origin HEAD:main
```

## Step 7: Approve the AGENTS.md proposal

Machine: omarchy-main, with the owner key.

Needs owner approval: yes. This changes the rules every agent loads.

The proposal targets `agents/AGENTS.md`. It shortens the "Shared knowledge" section and points to
the `using-knowledge` skill.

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

Check: `knowledge-remember index --project pdomain-data` lists the fact as `SLUG [pdomain-data]: ...`, and a
search from inside that project ranks it first.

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
- The `~/knowledge-links-before.txt` files from step 2.

Check: on every machine, `knowledge-sync` exits 0, the timer is listed, the plugins load, and
`knowledge-remember search` answers from the semantic service.

Undo: nothing was removed, so nothing to restore.
