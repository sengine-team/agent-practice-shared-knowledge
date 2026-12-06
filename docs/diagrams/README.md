---
kind: architecture
status: active
last_verified: 2026-12-06
---
# Local-first architecture

- [System context](context.svg) shows who uses Agent Practice Shared Knowledge and where hosted Git fits. Open the Agent Practice Shared Knowledge box to see its containers. [PlantUML source](context.puml)
- [Containers and data flow](container.svg) shows which component owns the facts, resolves configuration, and contacts each optional service. The service reads a checkout on its own host. [PlantUML source](container.puml)

The [implementation plan](../plans/2026-11-29-local-first.md) maps these components to the current commands, server, search service, and plugins.

Edit the `.puml` sources, never the SVGs. Shared labels live in [names.puml](names.puml). Run `just diagrams` from the repository root to re-render, and `just diagrams-check` to confirm the SVGs match.
