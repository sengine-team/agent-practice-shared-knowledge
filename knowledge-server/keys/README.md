# Knowledge server keys

Each `*.pub` file here is one SSH public key allowed to reach the knowledge git server.
`install-server.sh` turns them into `authorized_keys` for the `knowledge-git` account.

- `owner.pub` is the owner. It gets `KNOWLEDGE_ROLE=owner` and may push any path.
- `<host>.pub` is an agent key for that host (for example `omarchy-main.pub`). It gets
  `KNOWLEDGE_ROLE=agent KNOWLEDGE_HOST=<host>` and the pre-receive hook limits what it can push.

Only public keys belong here. Add a file, rerun `install-server.sh`, and commit.

Approving needs only a touch of the owner's security key. To require its PIN too, set
`owner_requires_pin=true` in `../server.conf` and rerun `install-server.sh`. That needs an
`sk-*` owner key; the installer refuses any other kind.
