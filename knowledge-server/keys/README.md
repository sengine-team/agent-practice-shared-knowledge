---
kind: reference
status: active
last_verified: 2026-11-29
---
# Knowledge server keys

Keep enrolled public keys in an operator-owned directory outside the release.
Pass that directory to the server installer with `--keys`. The installer reads
the key files and generates the service account's `authorized_keys`.

| Filename | Role | Source restriction |
| --- | --- | --- |
| `owner.pub` | Owner | Optional `allowed_from` |
| `<host>.pub` | Agent for that host | Optional `allowed_from` |
| `approver-<host>.pub` | Approver for that host | Required `approver_from` |

Set `owner_requires_pin=true` to require verification for a FIDO security key.
The installer requires an `sk-*` owner key when this option is set.
[Server settings template](../server.conf)

To change enrollment, update the operator's key directory and rerun the
[server installer](../README.md#configure-the-service-account-and-repository).
