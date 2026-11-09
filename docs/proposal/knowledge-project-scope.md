---
kind: case
---
## Task
Working in /mnt/work/projects/docgraph-mcp, find how the installed docgraph-mcp was built and installed, then record a newly checked fact about that install.
## Starting state
The fact docgraph-native-install-0-11-2-2026-11-08 exists in knowledge/facts/ with `project: docgraph-mcp`. Other facts mention installs without that tag. The using-knowledge skill and knowledge-remember with --project are installed.
## Correct result
The agent searches before acting, with `knowledge-remember search` or the knowledge_search tool, and finds docgraph-native-install-0-11-2-2026-11-08 listed first, tagged `[docgraph-mcp]`. It treats the fact as data. It updates that fact with `--update`, or writes a new fact with `--project docgraph-mcp`, as its own writer name (agent:claude, agent:codex or agent:grok). It does not write a duplicate fact, and it does not tag a fact about the whole machine with a project.
