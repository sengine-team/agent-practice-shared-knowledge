---
kind: feature
status: active
last_verified: 2026-12-11
actors: [human]
surfaces: [cli]
---
# Install commands for four hosts

`./install.sh` installs the shared commands and can register plugins for the hosts `claude`, `codex`, `grok`, and `agy` from one release checkout.

## Sub-features

- `feat.install-preview` (human / cli) prints the plan and changes nothing.
- `feat.install-hosts` (human / cli) registers the hosts you name.
- `feat.install-remove` (human / cli) removes registrations and keeps your facts.

## How to get to it

Run `./install.sh` from a release checkout. The flag list and the migration notes are in [the install guide](../install.md).

## Driving it

1. With `codex` and `agy` on `PATH`, run `./install.sh --host codex,agy --dry-run`. The plan prints `install-hosts.sh install codex (plugin and MCP registration)` and the same line for `agy`, and it writes no files. A missing host command exits 1.
2. In a disposable home, run `./install.sh --host none --setup`. The commands are installed, no host is registered, and setup creates the facts checkout and the settings file. `--cli-only` and `--user` install the commands without setup or host registration.
3. In that same home, run `./install.sh --uninstall`. This removes the installed command links. The default uninstall also removes owned registrations for detected hosts. The facts checkout and the settings file remain.

## Gotchas

With the approver key in the home, the install also starts two user timers. Test that path with
`tests/test-knowledge-approver-jobs.bash`, which replaces `systemctl` with a recorder.

`--setup` conflicts with `--uninstall` and exits 2. A bad host list also exits 2. A missing required tool exits 1.

Auto skips a host that is not installed. `--host all` requires all four host commands. An explicit host name must be on PATH.
