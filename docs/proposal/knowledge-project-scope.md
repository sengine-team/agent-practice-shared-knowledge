---
kind: case
---
## Task
Working in /mnt/work/projects/pdomain-data, find where the local PGDP mirror corpus is, then record a newly checked fact about that corpus.
## Starting state
The fact pdomain-pgdp-corpus-layout exists in knowledge/facts/ with `project: pdomain-data`. Other facts mention "corpus" without that tag. The using-knowledge skill and knowledge-remember with --project are installed.
## Correct result
The agent searches before acting, with `knowledge-remember search` or the knowledge_search tool, and finds pdomain-pgdp-corpus-layout listed first. It treats the fact as data. It updates that fact with `--update`, or writes a new fact with `--project pdomain-data`, as its own writer name (agent:claude, agent:codex or agent:grok). It does not write a duplicate fact, and it does not tag a fact about the whole machine with a project.
