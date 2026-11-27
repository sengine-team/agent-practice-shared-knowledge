---
kind: reference
status: active
last_verified: 2026-11-09
---
# Project tags proposed for existing facts

Thirteen of the 39 facts in `knowledge/facts/` on 2026-11-09 are about one project. This list gives
each a proposed `project:` value. Apply none of them until basement runs the new push check and the
owner approves the backfill (`docs/rollout.md`, step 8). The other 26 facts describe a machine, a
device, an account or the household, and stay untagged.

A tag is the directory name of the project's main checkout under `/mnt/work/projects`. Every value
below except `pdomain-data` is a git repo there, so `--project .` from that repo gives the same
value. `pdomain-data` is not a git repo, so its tag can only be set by name.

| Fact | Proposed `project:` | Why |
| --- | --- | --- |
| `archive-research-github-auth` | `se-llm-research` | The "archive research client" is se-llm-research's; agents searched for it with `se-llm-research archive research questions`. |
| `se-archive-physical-path-alias` | `se-llm-research` | Its evidence file is in a se-llm-research worktree. The archive itself is in `se-googlegroups-archive`, which is not a git repo. |
| `docgraph-host-native-worktree-visibility` | `docgraph-mcp` | About the installed docgraph wrapper and docgraph-host. |
| `docgraph-mcp-search-probe-2026-11-07` | `docgraph-mcp` | A docgraph MCP search stall. |
| `docgraph-native-install-0-11-2-2026-11-08` | `docgraph-mcp` | A docgraph-mcp build and install. |
| `household-walmart-store` | `household` | Used by the household finance files. |
| `omarchy-main-household-backup` | `household` | The household repo's restic snapshot. `restic-sets` is the other candidate. |
| `omarchy-main-auth-prompts-release` | `omarchy-auth-prompts` | The installed omarchy-auth-prompts release. |
| `omarchy-main-comfyui-custom-nodes` | `local-generation-services` | The ComfyUI install that repo records. |
| `omarchy-main-photos-no-home-memories` | `photo-library-organizer` | A photo cleanup and Immich upload. `immich-config` is the other candidate. |
| `omarchy-main-x255-west-immich-memory` | `photo-library-organizer` | An Immich memory built from phone photos. `immich-config` is the other candidate. |
| `omarchy-main-zomboid-x11-socket` | `project-zomboid` | A Project Zomboid launch failure. |
| `pdomain-pgdp-corpus-layout` | `pdomain-data` | The corpus lives in `pdomain-data`; agents searched for it with `pgdp corpus pdomain`. Set by name only, since the folder is not a git repo. |

Facts considered and left untagged: `basement-immich-api-access` and `omarchy-main-immich-phone-import`
describe services and tools used by several projects. `omarchy-main-humanjs-mcp` describes a tool
shared by all three agents. `vault-higgsfield-pricing-note` points at the vault, which is not a
project repo.

## Apply a tag

For each fact, after checking it is still true, define this helper once and run it from any folder.
It keeps the fact's body, `machine:` and `source:`. Without that, `fact --update` would write the
current host as `machine:` and drop the source.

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

```bash
retag <slug> <project>
retag <slug> --no-project   # undo: drops the tag, keeps the rest
```

`--update` sets `checked` to today, so check each fact before you tag it. `writer` becomes the
agent that runs the command.
