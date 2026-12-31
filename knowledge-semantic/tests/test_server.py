from __future__ import annotations

import json
import shutil
import socket
import subprocess
import threading
import urllib.error
import urllib.parse
import urllib.request
from contextlib import contextmanager
from pathlib import Path
from typing import TYPE_CHECKING, final
from unittest.mock import Mock

import pytest

from knowledge_semantic.cli import main
from knowledge_semantic.index import Index
from knowledge_semantic.refresh import RefreshPolicy, Service
from knowledge_semantic.server import Handler, KnowledgeHTTPServer, make_server
from tests.fakes import (
    FakeEmbedder,
    commit_all,
    is_obj_dict,
    is_obj_list,
    wait_until,
    write_fact,
)

if TYPE_CHECKING:
    from collections.abc import Generator, Iterator


def test_service_requires_an_explicit_model(
    repo: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    db = tmp_path / "missing.sqlite"
    with pytest.raises(SystemExit) as error:
        main(["serve", "--repo", str(repo), "--db", str(db), "--port", "-1"])
    assert error.value.code == 2
    assert "--model" in capsys.readouterr().err
    assert not db.exists()


@final
class Running:
    def __init__(self, service: Service, server: KnowledgeHTTPServer) -> None:
        self.service: Service = service
        self.base: str = f"http://127.0.0.1:{server.server_address[1]}"

    def get(self, path: str) -> tuple[int, dict[str, object]]:
        try:
            with urllib.request.urlopen(self.base + path, timeout=10) as resp:
                status: int = resp.status
                body: object = json.load(resp)
        except urllib.error.HTTPError as err:
            status = err.code
            body = json.load(err)
        assert is_obj_dict(body)
        return status, body


@final
class Clock:
    def __init__(self) -> None:
        self.now: float = 0.0

    def __call__(self) -> float:
        return self.now


@pytest.fixture
def clock() -> Clock:
    return Clock()


@pytest.fixture
def running(repo: Path, tmp_path: Path, clock: Clock) -> Iterator[Running]:
    service = Service(
        repo,
        Index(tmp_path / "i.sqlite"),
        FakeEmbedder(),
        RefreshPolicy(check_interval=10.0, clock=clock),
    )
    service.refresh_now()
    server = make_server(service, "127.0.0.1", 0)
    thread = threading.Thread(
        target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True
    )
    thread.start()
    try:
        yield Running(service, server)
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


def test_search_happy_path(running: Running) -> None:
    status, body = running.get("/search?q=" + urllib.parse.quote("gpu vram") + "&k=2")
    assert status == 200
    assert body["model"] == "fake-model"
    assert isinstance(body["commit"], str)
    results = body["results"]
    assert is_obj_list(results)
    assert len(results) == 2


def test_cli_queries_only_the_enabled_service(
    running: Running, repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    cli = Path(__file__).resolve().parents[2] / "knowledge-sync/bin/knowledge-remember"
    config = tmp_path / "config.json"
    embedder = running.service.embedder
    assert isinstance(embedder, FakeEmbedder)
    for key in ("KNOWLEDGE_HOSTNAME", "KNOWLEDGE_REPO", "KNOWLEDGE_SEMANTIC_URL"):
        monkeypatch.delenv(key, raising=False)

    def bash_path(path: Path) -> str:
        if path.drive:
            return subprocess.check_output(
                ["cygpath", "-u", str(path)], text=True
            ).strip()
        return str(path)

    # Windows can launch System32's WSL bash before searching PATH for MSYS2.
    bash = shutil.which("bash")
    assert bash is not None
    script = bash_path(cli)
    scratch = bash_path(tmp_path)
    monkeypatch.setenv("KNOWLEDGE_CONFIG", bash_path(config))
    monkeypatch.setenv("XDG_DATA_HOME", scratch)
    monkeypatch.setenv("TMPDIR", scratch)
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    monkeypatch.setenv("no_proxy", "127.0.0.1")

    def search(enabled: bool, url: str, *options: str) -> str:
        config.write_text(
            json.dumps(
                {
                    "version": 1,
                    "facts_repo": bash_path(repo),
                    "host": "test-host",
                    "semantic": {"enabled": enabled, "url": url},
                }
            )
        )
        result = subprocess.run(
            [bash, script, "search", *options, "gpu", "vram"],
            cwd=tmp_path,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        assert result.returncode == 0, (
            f"{result.args!r} exited {result.returncode}\n"
            f"stdout: {result.stdout}\nstderr: {result.stderr}"
        )
        return result.stdout

    query = "gpu vram"
    assert "gpu-vram" in search(False, running.base)
    assert query not in embedder.texts_embedded
    assert "gpu-vram" in search(True, running.base)
    assert embedder.texts_embedded.count(query) == 1
    assert "gpu-vram" in search(True, running.base, "--keyword")
    assert embedder.texts_embedded.count(query) == 1
    with socket.socket() as endpoint:
        endpoint.bind(("127.0.0.1", 0))
        _host, port = endpoint.getsockname()
        assert "gpu-vram" in search(True, f"http://127.0.0.1:{port}")


def test_health(running: Running) -> None:
    running.get("/search?q=gpu")
    status, body = running.get("/health")
    assert status == 200
    assert body["ok"] is True
    assert body["facts"] == 3
    assert body["model"] == "fake-model"


def test_health_reports_indexed_model_when_another_process_publishes(
    running: Running, repo: Path
) -> None:
    other = Index(running.service.index.path)
    other.refresh(repo, FakeEmbedder("other"))

    assert running.get("/health") == (
        200,
        {"ok": True, "commit": other.commit(), "facts": 3, "model": "other"},
    )
    assert running.get("/search?q=gpu") == (503, {"error": "index not ready"})


def test_health_hides_checkpointed_count_and_model(
    running: Running, repo: Path
) -> None:
    for number in range(33):
        write_fact(repo, f"new-{number:02d}", "A new fact.")
    commit_all(repo)
    index = Index(running.service.index.path)
    embedder = FakeEmbedder()
    embedder.fail_on_call = 2
    with pytest.raises(RuntimeError, match="simulated kill"):
        index.refresh(repo, embedder)
    assert index.count() == 35
    assert running.get("/health") == (
        200,
        {"ok": True, "commit": None, "facts": 0, "model": None},
    )
    assert running.get("/search?q=gpu") == (
        200,
        {"commit": None, "model": None, "results": []},
    )


@pytest.mark.parametrize(
    "path",
    [
        "/search",
        "/search?q=",
        "/search?q=%20%20",
        "/search?q=" + "a" * 501,
        "/search?q=x&k=0",
        "/search?q=x&k=51",
        "/search?q=x&k=abc",
    ],
)
def test_bad_requests(running: Running, path: str) -> None:
    status, body = running.get(path)
    assert status == 400
    assert "error" in body


def test_unknown_path_is_404(running: Running) -> None:
    assert running.get("/nope")[0] == 404


def test_new_commit_picked_up_after_interval(
    running: Running, repo: Path, clock: Clock
) -> None:
    _, first = running.get("/search?q=gpu")
    write_fact(repo, "new-thing", "A brand new zebra fact.")
    head = commit_all(repo)

    clock.now = 5.0  # inside the interval: stale index still served
    _, stale = running.get("/search?q=brand+new+zebra+fact")
    assert stale["commit"] == first["commit"]

    clock.now = 20.0
    _, served = running.get("/search?q=brand+new+zebra+fact")
    assert (
        served["commit"] == first["commit"]
    )  # answered from the current snapshot, not inline

    def moved() -> bool:
        return running.get("/search?q=brand+new+zebra+fact")[1]["commit"] == head

    wait_until(moved)
    _, fresh = running.get("/search?q=brand+new+zebra+fact")
    results = fresh["results"]
    assert is_obj_list(results)
    top = results[0]
    assert is_obj_dict(top)
    assert top["slug"] == "new-thing"


def test_first_build_runs_in_background(
    repo: Path, tmp_path: Path, clock: Clock
) -> None:
    embedder = FakeEmbedder()
    release = threading.Event()

    def block() -> None:
        release.wait(10)

    embedder.on_embed = block
    service = Service(
        repo, Index(tmp_path / "f.sqlite"), embedder, RefreshPolicy(clock=clock)
    )
    server = make_server(service, "127.0.0.1", 0)
    thread = threading.Thread(
        target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True
    )
    thread.start()
    try:
        running = Running(service, server)
        status, body = running.get(
            "/search?q=gpu"
        )  # returns while the build is blocked
        assert status == 200
        assert body["commit"] is None
        assert body["model"] is None
        assert body["results"] == []
        assert running.get("/health") == (
            200,
            {"ok": True, "commit": None, "facts": 0, "model": None},
        )
        release.set()
        wait_until(lambda: service.index.state().commit is not None)
        assert running.get("/search?q=gpu")[1]["commit"] is not None
    finally:
        release.set()
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


def test_refresh_throttle_is_rechecked_under_the_state_lock(
    repo: Path, tmp_path: Path, clock: Clock, monkeypatch: pytest.MonkeyPatch
) -> None:
    service = Service(
        repo,
        Index(tmp_path / "race.sqlite"),
        FakeEmbedder(),
        RefreshPolicy(check_interval=10.0, clock=clock),
    )
    clock.now = 20.0
    monkeypatch.setattr(service, "_last_check", 0.0)
    worker_factory = Mock()

    @contextmanager
    def completed_competing_refresh() -> Generator[None]:
        monkeypatch.setattr(service, "_last_check", clock.now)
        yield

    monkeypatch.setattr("knowledge_semantic.refresh.threading.Thread", worker_factory)
    monkeypatch.setattr(service, "_refresh_state_lock", completed_competing_refresh())
    service.ensure_fresh()

    worker_factory.assert_not_called()


def test_restart_with_new_model_and_same_head_reembeds(
    repo: Path, tmp_path: Path, clock: Clock
) -> None:
    index = Index(tmp_path / "m.sqlite")
    Service(repo, index, FakeEmbedder("a"), RefreshPolicy(clock=clock)).refresh_now()
    new = FakeEmbedder("b")
    service = Service(repo, index, new, RefreshPolicy(clock=clock))
    service.ensure_fresh()
    wait_until(lambda: index.model() == "b")
    wait_until(lambda: index.state().commit is not None)
    assert len(new.texts_embedded) == 3


def test_internal_error_in_search_is_500_without_leak(
    running: Running, monkeypatch: pytest.MonkeyPatch
) -> None:
    def boom(_self: Service) -> None:
        msg = "secret-query-text"
        raise RuntimeError(msg)

    monkeypatch.setattr(Service, "ensure_fresh", boom)
    status, body = running.get("/search?q=secret-query-text")
    assert (status, body) == (500, {"error": "internal"})


def test_internal_error_in_health_is_500(
    running: Running, monkeypatch: pytest.MonkeyPatch
) -> None:
    def boom(_self: Index) -> None:
        msg = "db gone"
        raise RuntimeError(msg)

    monkeypatch.setattr(Index, "state", boom)
    assert running.get("/health") == (500, {"error": "internal"})


def test_malformed_target_is_400(running: Running) -> None:
    host, _, port = running.base.removeprefix("http://").partition(":")
    with socket.create_connection((host, int(port)), timeout=10) as sock:
        sock.sendall(b"GET http://[bad/search?q=x HTTP/1.0\r\n\r\n")
        reply = sock.recv(4096)
    assert reply.startswith(b"HTTP/1.0 400")


def test_handler_has_socket_timeout() -> None:
    assert Handler.timeout == 10


def test_search_503_when_slots_exhausted(running: Running) -> None:
    slots = running.service.search_slots
    held = 0
    while slots.acquire(blocking=False):
        held += 1
    try:
        assert running.get("/search?q=gpu") == (503, {"error": "busy"})
    finally:
        for _ in range(held):
            slots.release()
    assert running.get("/search?q=gpu")[0] == 200


def test_search_result_has_project(running: Running, repo: Path) -> None:
    write_fact(repo, "tagged", "Tagged gpu fact.", project="proj-a")
    commit_all(repo)
    running.service.refresh_now()
    _, body = running.get("/search?q=tagged+gpu+fact&k=10&project=proj-a")
    results = body["results"]
    assert is_obj_list(results)
    first = results[0]
    assert is_obj_dict(first)
    assert first["slug"] == "tagged"
    assert first["project"] == "proj-a"
    other = next(r for r in results if is_obj_dict(r) and r["slug"] == "gpu-vram")
    assert is_obj_dict(other)
    assert other["project"] is None


def test_search_result_has_scope(running: Running, repo: Path) -> None:
    write_fact(repo, "tagged-host", "Tagged gpu host fact.", scope="host:workstation")
    commit_all(repo)
    running.service.refresh_now()
    _, body = running.get("/search?q=tagged+gpu+fact&k=10&scope=host%3Aworkstation")
    results = body["results"]
    assert is_obj_list(results)
    first = results[0]
    assert is_obj_dict(first)
    assert first["slug"] == "tagged-host"
    assert first["scope"] == "host:workstation"
    assert first["project"] is None


def test_search_project_boost_never_hides(running: Running, repo: Path) -> None:
    write_fact(repo, "zzz-mine", "zebra giraffe lemur", project="mine")
    commit_all(repo)
    running.service.refresh_now()
    _, plain = running.get("/search?q=gpu+vram&k=2")
    _, boosted = running.get("/search?q=gpu+vram&k=2&project=mine")

    def slugs(body: dict[str, object]) -> list[str]:
        results = body["results"]
        assert is_obj_list(results)
        out: list[str] = []
        for r in results:
            assert is_obj_dict(r)
            slug = r["slug"]
            assert isinstance(slug, str)
            out.append(slug)
        return out

    plain_slugs = slugs(plain)
    assert len(plain_slugs) == 2
    assert "zzz-mine" not in plain_slugs  # outside the first k, inside the top 2k
    # The project's fact leads; the plain results follow unchanged, in rank order.
    assert slugs(boosted) == ["zzz-mine", *plain_slugs]


@pytest.mark.parametrize(
    "project", ["bad%20name", "a%2Fb", "-lead", "", "x" * 101, "..%2F..", "a%00b"]
)
def test_search_bad_project_400(running: Running, project: str) -> None:
    status, body = running.get(f"/search?q=gpu&project={project}")
    assert status == 400
    assert "project" in str(body["error"])


def test_search_underscore_project_ok(running: Running) -> None:
    assert running.get("/search?q=gpu&project=_dc-foo")[0] == 200


@pytest.mark.parametrize("scope", ["Host%3Ademo", "host%3Abad%20name", "host%3A"])
def test_search_bad_scope_400(running: Running, scope: str) -> None:
    status, body = running.get(f"/search?q=gpu&scope={scope}")
    assert status == 400
    assert "scope" in str(body["error"])


def test_search_rejects_project_and_scope_together(running: Running) -> None:
    status, body = running.get("/search?q=gpu&project=demo&scope=host%3Ademo")
    assert status == 400
    assert "project and scope" in str(body["error"])


@pytest.mark.parametrize(
    "selector", ["project=one&project=two", "scope=host%3Aone&scope=host%3Atwo"]
)
def test_search_rejects_duplicate_selector(running: Running, selector: str) -> None:
    status, body = running.get(f"/search?q=gpu&{selector}")
    assert status == 400
    assert "only be given once" in str(body["error"])
