---
kind: architecture
status: draft
last_verified: 2026-11-29
---
# Proposed local-first architecture

- [System context](context.svg) shows who uses Agent Knowledge and where hosted Git fits. Open the Agent Knowledge box to see its containers. [PlantUML source](context.puml)
- [Containers and data flow](container.svg) shows which component owns the facts, resolves configuration, and contacts each optional service. The service reads a checkout on its own host. [PlantUML source](container.puml)

The [implementation plan](../plans/2026-11-29-local-first.md) maps these components to the current commands, server, search service, and plugins.
