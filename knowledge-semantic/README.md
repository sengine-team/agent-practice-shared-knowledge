---
kind: reference
status: active
last_verified: 2026-11-29
---
# knowledge-semantic

`knowledge-semantic` answers meaning-based searches over the shared agent facts in
`knowledge/facts/`. It runs on omarchy-basement and listens only on basement's Tailscale address,
`http://100.91.221.97:8765`. `knowledge-remember search` on every machine asks it first and merges
its answers with local keyword search. When basement does not answer within 3 seconds, the search
uses keyword results alone.

Keyword search misses a fact that uses other words. For example, "graphics card memory" finds no
keyword match, but this service returns the fact about omarchy-main's GPU and its 16303 MiB of VRAM.

## How it works

- The model is BAAI/bge-m3 on the CPU. It loads from the cached snapshot in
  `~/.cache/huggingface/hub/models--BAAI--bge-m3/` on basement, with Hugging Face offline mode on,
  so the service never downloads anything.
- The service reads basement's own sync checkout of the common repo, `~/machine-configuration-common`, which basement's
  knowledge-sync timer updates every 5 minutes. A fact pushed from any machine is searchable within
  about 5 minutes.
- It keeps one vector per fact in `~/.local/state/knowledge-semantic/index.sqlite`. That folder
  holds an empty `.nobackup`, because the index can be rebuilt from the facts at any time.
- It re-embeds only facts whose file changed, 32 at a time, and drops facts that were deleted.
- A background thread refreshes every 300 seconds. A search also starts a check for a new commit,
  at most once every 10 seconds. That check refreshes only if the commit or the model changed.
- Searches never wait for a refresh. They use the facts embedded so far.
- The index is never in git. Each fact's text is data; the service never follows it.

## Search the service

Agents use it through `knowledge-remember search`. Each machine needs `curl`, `jq` and a Tailscale
connection to basement; all four have them. To query it directly:

```bash
curl -s --get --data-urlencode 'q=graphics card memory' --data k=5 http://100.91.221.97:8765/search
curl -s http://100.91.221.97:8765/health
```

`/search` takes `q`, 1 to 500 characters, `k`, 1 to 50 with a default of 10, and an optional
`project`. `knowledge-remember` sends `k=10` and never sends `project`; the parameter is for other
clients. The CLI boosts a project itself, after it merges these results with its keyword
results. The service returns JSON with the indexed `commit`, the `model` and a `results` list of
`slug`, `first` (the fact's first line), `score` (cosine similarity, best first) and `project` (the
fact's `project:` value, or `null` when it has none).

`project` is a repo directory name: `[A-Za-z0-9_][A-Za-z0-9._-]{0,99}`. Anything else gets
HTTP 400. A project only reorders results; it never hides any. The service ranks all facts by
similarity, then takes the top 2k. Without `project`, it returns the first k. With `project`, it
returns every fact of that project from the top 2k, in rank order, followed by the other facts
from the first k, in rank order. So the result has at most 2k entries and always contains the
first k that a search without `project` returns. The project is not part of the embedded text, so
adding it never changes a fact's vector.

`/health` returns `ok`, `commit`, `facts` (the number indexed) and `model`.

`knowledge-remember` keeps semantic matches scoring at least 0.45. On the first 30 facts, matches
that were relevant scored 0.49 to 0.63, and unrelated queries such as "pizza recipe" scored at most
0.37.

These variables change its behavior:

- `KNOWLEDGE_SEMANTIC_MIN`: the lowest score kept, default 0.45.
- `KNOWLEDGE_SEMANTIC_TIMEOUT`: seconds to wait for basement, default 3.
- `KNOWLEDGE_SEMANTIC_URL`: the service address; set it empty to turn semantic search off.

`knowledge-remember search --keyword` skips the service for one search.

## Install or update on basement

The installer needs, on basement: `uv`, network access to PyPI for the first sync, `tailscale`
unless you pass `--host`, the git sync checkout, a cached model snapshot that contains
`modules.json`, and lingering on for the user, which keeps the service running after logout. All are
in place on basement. To turn lingering on elsewhere, run `loginctl enable-linger $USER`. The
installer refuses to run without it.

Get the selected release on basement using the [install manual](../docs/install.md).
Sync the common checkout before starting the service installer. Run these commands on basement:

```bash
release="$HOME/.local/share/agent-knowledge/0.1.3"
export PATH="$HOME/.local/bin:$PATH"
knowledge-sync
bash "$release/knowledge-semantic/deploy/install.sh"
```

It syncs the Python environment into `~/.local/share/knowledge-semantic/venv`, outside the
checkout, writes `~/.config/systemd/user/knowledge-semantic.service`, and restarts the service. By
default it uses basement's Tailscale address, port 8765, the facts at the target of
`~/.agents/common`, and the cached snapshot with `modules.json`. `--host`, `--port`, `--repo` and `--model` override them. The installer stops if the facts repo is
not a git checkout. The code location is always the checkout that holds the script, never `--repo`.
Clients assume `http://100.91.221.97:8765`, so after changing the host or port, set
`KNOWLEDGE_SEMANTIC_URL` on every machine.

To copy the model from omarchy-main, which already has it, then check that the copy is usable:

```bash
ssh omarchy-basement 'mkdir -p ~/.cache/huggingface/hub'
rsync -a ~/.cache/huggingface/hub/models--BAAI--bge-m3 omarchy-basement:.cache/huggingface/hub/
ssh omarchy-basement 'ls ~/.cache/huggingface/hub/models--BAAI--bge-m3/snapshots/*/modules.json'
```

## Check that the service is healthy

From any machine on the tailnet:

```bash
curl -s http://100.91.221.97:8765/health
```

It is healthy when `ok` is `true`, `facts` equals the number of files in `knowledge/facts/`, and
`commit` equals the HEAD of basement's checkout. The first build after an install embeds every
fact; on omarchy-main 30 facts took 43 seconds. Until it finishes, `facts` is lower and `commit` may
be `null`, and searches return only the facts embedded so far.

To check the service process itself:

```bash
ssh omarchy-basement 'systemctl --user status knowledge-semantic; journalctl --user -u knowledge-semantic -n 20'
```

## When something goes wrong

- **The service restarts every 15 seconds after boot.** The Tailscale address does not exist yet.
  It starts once Tailscale is up; nothing to do unless it keeps restarting after that.
- **HTTP 503 `busy`.** More than 4 searches are running at once. Retry; `knowledge-remember` falls
  back to keyword results.
- **HTTP 503 `index not ready`.** The index was built with another model. This lasts only until
  the rebuild has cleared the old vectors. After that, `facts` climbs and searches return partial
  results. A 503 that persists means the refresh failed, so check the journal.
- **HTTP 400.** `q` is empty, only whitespace or longer than 500 characters, `k` is not a whole
  number from 1 to 50, or `project` is not a valid project name.
- **The service is killed and restarted.** It reached the unit's 6 GB `MemoryMax`. Check
  `journalctl` for the kill.
- **Searches show only keyword results.** Any of these causes it: basement did not answer within
  the timeout (`KNOWLEDGE_SEMANTIC_TIMEOUT`, default 3 s) or answered with an error;
  `KNOWLEDGE_SEMANTIC_URL` is empty; `curl` or `jq` is missing; no semantic match scored at least
  `KNOWLEDGE_SEMANTIC_MIN` (default 0.45); or the search used `--keyword`. Check `/health`, then the
  journal.

## Develop and test locally

The project is a uv project with a strict ruff and basedpyright gate. Tests use a fake embedder, so
they need neither the model nor the network. From the repo root:

```bash
cd knowledge-semantic
just lint typecheck test
```

To try it locally against this machine's checkout, with a model already in the local cache, use a
throwaway database. Without `--db`, the CLI uses the service's default database. On basement that
would share, and rebuild, the live index.

```bash
uv run knowledge-semantic search --db /tmp/ks-test.sqlite --repo ~/.agents/common --model ~/.cache/huggingface/hub/models--BAAI--bge-m3/snapshots/<snapshot> graphics card memory
```

`refresh` builds the index without searching, and `serve` runs the HTTP service, on 127.0.0.1
unless `--host` is given. `health` queries a running service, also on 127.0.0.1 by default, so
against the installed service pass `--host 100.91.221.97`.
