---
kind: reference
status: active
last_verified: 2026-12-16
---
# Knowledge server keys

The installer grants owner access only to keys listed by fingerprint in the server settings.
Keep enrolled public keys in an operator-owned directory outside the release. Pass that directory
with `--keys` to generate the service account's `authorized_keys`.

| Filename | Role | Source restriction |
| --- | --- | --- |
| `owner.pub` or `owner-<name>.pub` | Owner, with a listed fingerprint | Optional `allowed_from` |
| `<host>.pub` | Agent for that host | Optional `allowed_from` |
| `approver-<host>.pub` | Approver for that host | Required `approver_from` |

## Add an owner key

1. Use a trusted copy of the owner's public key. Run `ssh-keygen -l -E sha256 -f path/to/key.pub`
   and copy the `SHA256:…` fingerprint from the second column.
2. Add the fingerprint to `owner_fingerprints` in the `server.conf` file you pass with `--config`.
   Separate fingerprints with commas and use no spaces. The live installer checks the
   resolved settings file and every parent directory for root ownership and root-only
   write access before it changes enrollment. The same check applies to a staged write
   run as root.
   [Server settings template](../server.conf)
3. Copy the key into the enrollment directory as `owner.pub` or `owner-<name>.pub`. Include the
   fingerprint of every existing owner key before rerunning the installer. An unlisted owner file
   stops enrollment before the installer changes the existing authorization.
   [Server installer](../README.md#configure-the-service-account-and-repository)

Set `owner_requires_pin=true` to require verification for every enrolled owner key. With this
setting, each owner key must use an OpenSSH security key type (`sk-*`).

## Check existing owner keys before an upgrade

1. Compare the SHA256 fingerprint of each owner public key with its fingerprint in the current
   enrollment. Stop the upgrade if any fingerprint is missing or differs.
2. Add every verified fingerprint to `owner_fingerprints` in the root-owned settings file. Keep
   the values in that operator configuration, outside the repository.
