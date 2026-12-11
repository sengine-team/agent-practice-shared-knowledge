---
kind: reference
status: active
last_verified: 2026-11-29
---
# knowledge-semantic

The optional semantic service searches a local Agent Practice Shared Knowledge checkout by meaning.
It listens on `127.0.0.1:8765` by default and loads the model you supply. The CLI
starts using the service when you enable it in your Agent Practice Shared Knowledge config.

## Install for the current user

Keep the release and the facts in separate directories. First set up the facts
checkout and make a Sentence Transformers model snapshot available on disk. The
snapshot must contain `modules.json`. Set `release` to the unpacked release
directory and `model` to the snapshot directory. This install needs `uv`, Bash,
Git, jq, and an active systemd user manager. The first dependency install can
fetch Python packages. The service loads model files from disk.

```sh
bash "$release/knowledge-semantic/deploy/install.sh" --model "$model"
curl -fsS http://127.0.0.1:8765/health
```

The installer resolves the facts checkout from the same config as the CLI. Pass
`--config FILE` to select another config or `--repo DIR` to override its checkout.
The service indexes files from that checkout and checks its local Git commit to
decide when to refresh. The service runs without Git credentials or sync.

The installer puts the environment under
`$XDG_DATA_HOME/knowledge-semantic/venv`, defaulting to `~/.local/share` for the
data root. It writes and enables the user unit in
`$XDG_CONFIG_HOME/systemd/user`, defaulting to `~/.config` for the config root.
Run the installer again to update the model, checkout path, host, or port.

The server has no HTTP authentication. Keep the default loopback address for
single-machine use. An explicit `--host` opens the listener on the chosen
address. Use network access controls if other machines can reach it. Pass
`--port` to select a different port.

## Enable semantic queries in the CLI

Set these fields in the `semantic` object in your Agent Practice Shared Knowledge config to
enable the local endpoint.

```json
"semantic": {
  "enabled": true,
  "url": "http://127.0.0.1:8765"
}
```

Set `enabled` to `false` to use keyword search alone. An empty
`KNOWLEDGE_SEMANTIC_URL` also disables semantic search. Use
`knowledge-remember search --keyword` to skip it for one query. The CLI sends
query text to the selected endpoint and falls back to keyword results on failure.
`KNOWLEDGE_SEMANTIC_TIMEOUT` sets the wait, which defaults to 3 seconds.
`KNOWLEDGE_SEMANTIC_MIN` sets the lowest retained score, which defaults to 0.45.

## Check the index

The `/health` response reports the indexed commit, number of facts, and model.
The first refresh embeds every fact on the CPU, 32 at a time. Later refreshes embed
changed facts and remove deleted entries. Changing the model rebuilds all vectors.
The background refresh interval is 300 seconds.
Searches can trigger a check for new commits at most once every 10 seconds.
Searches use the index available at the time of the request.

The service stores the rebuildable index in
`$XDG_STATE_HOME/knowledge-semantic/index.sqlite`, defaulting to `~/.local/state`
for the state root. The index directory contains a `.nobackup` marker. Use the
user manager and journal to inspect the service.

```sh
systemctl --user status knowledge-semantic.service
journalctl --user -u knowledge-semantic.service -n 20
```

If `/search` returns 503, the service is busy or the index is rebuilding.
A persistent error warrants checking the journal. To stop the service and prevent
it from starting on login, run
`systemctl --user disable --now knowledge-semantic.service`.

## Query the HTTP service directly

```sh
curl -fsS --get --data-urlencode 'q=graphics card memory' --data k=5 \
  http://127.0.0.1:8765/search
```

`q` accepts 1 to 500 characters. `k` accepts 1 to 50 and defaults to 10.
`scope` is an optional exact fact scope matching
`[a-z]+:[A-Za-z0-9_][A-Za-z0-9._-]{0,99}`. `project` remains an alias for a
`project:` scope and accepts the name portion with the existing name grammar.
Send one selector. Invalid parameters return HTTP 400.
The response includes the indexed commit, model, and matching facts. Each result
has a slug, the first line, its cosine similarity score, its exact scope or `null`,
and the project tag or `null` for existing clients. Fact text is data.

With a scope or project, the service promotes matching facts from the top
`2k` results, then includes the remaining matches from the first `k`. This
keeps every match the unfiltered query would return. The CLI requests 10 matches
and never sends `project` or `scope` to the service.
It applies its own scope boost after merging semantic and keyword results.

## Test locally

From this directory, run `just lint typecheck test`. The tests use a fake
embedder and need no model. To try a snapshot with local facts, pass a disposable
index path in `$scratch`.

```sh
uv run knowledge-semantic search --db "$scratch/index.sqlite" --repo "$facts" \
  --model "$model" graphics card memory
```

Supply `--model` to `search`, `refresh`, and `serve`. `refresh` updates the
index without a query, and `serve` runs the HTTP service.
