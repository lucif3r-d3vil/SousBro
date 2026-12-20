"""Job API lifecycle on fakeredis: POST /import -> queued -> worker -> done/failed."""

from __future__ import annotations

import json
from collections.abc import Callable, Iterator
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient
from rq import Queue, SimpleWorker

from sousbro import jobs
from sousbro.api.main import app
from sousbro.importers.video import (
    VideoConfig,
    VideoExtractError,
    VideoImporter,
    classify_ytdlp_error,
)
from tests.conftest import html_response, override_api
from tests.test_llm import DRAFT, make_llm, reply
from tests.test_video import SHORT_URL, FakeFetcher, FakeTranscriber, info

HUMMUS_URL = "https://www.loveandlemons.com/hummus-recipe/"
ROBOTS_URL = "https://www.loveandlemons.com/robots.txt"


@pytest.fixture
def setup(
    make_importer: Callable[..., Any], monkeypatch: pytest.MonkeyPatch
) -> Iterator[tuple[TestClient, Queue]]:
    web, _ = make_importer(
        {
            ROBOTS_URL: httpx.Response(200, text="User-agent: *\nDisallow: /private/\n"),
            HUMMUS_URL: html_response("loveandlemons_hummus.html"),
        }
    )
    llm, _ = make_llm(reply(json.dumps(DRAFT)))
    video = VideoImporter(
        llm,
        VideoConfig(),
        fetcher=FakeFetcher(info("ytdlp_youtube_short_caption.json")),
        transcriber=FakeTranscriber(),
    )
    service, queue = override_api(web, video)
    monkeypatch.setattr(jobs, "_service", service)  # what the worker uses
    yield TestClient(app), queue
    app.dependency_overrides.clear()


def run_worker(queue: Queue) -> None:
    SimpleWorker([queue], connection=queue.connection).work(burst=True)


def test_job_lifecycle_web(setup: tuple[TestClient, Queue]) -> None:
    client, queue = setup
    resp = client.post("/import", json={"url": HUMMUS_URL})
    assert resp.status_code == 202
    job_id = resp.json()["job_id"]

    queued = client.get(f"/jobs/{job_id}").json()
    assert queued["status"] == "queued"
    assert queued["result"] is None

    job = queue.fetch_job(job_id)
    assert job is not None
    assert job.timeout == jobs.JOB_TIMEOUT_SEC
    assert job.result_ttl == jobs.RESULT_TTL_SEC
    assert job.failure_ttl == jobs.RESULT_TTL_SEC

    run_worker(queue)
    done = client.get(f"/jobs/{job_id}").json()
    assert done["status"] == "done"
    assert done["progress"] == "done"
    assert done["error"] is None
    assert done["result"]["status"] == "ok"
    assert done["result"]["extraction_method"] == "schema"
    assert done["result"]["recipe"]["title"] == "BEST Hummus"
    assert queue.connection.ttl(f"rq:job:{job_id}") > 0  # results expire


def test_job_routes_video_urls(setup: tuple[TestClient, Queue]) -> None:
    client, queue = setup
    job_id = client.post("/import", json={"url": SHORT_URL}).json()["job_id"]
    run_worker(queue)
    body = client.get(f"/jobs/{job_id}").json()
    assert body["status"] == "done"
    assert body["result"]["extraction_method"] == "video"
    assert body["result"]["recipe"]["source_author"] == "@priyacooks"


def test_failed_job_reports_error_code(setup: tuple[TestClient, Queue]) -> None:
    client, queue = setup
    job_id = client.post("/import", json={"url": "https://www.loveandlemons.com/private/x"}).json()[
        "job_id"
    ]
    run_worker(queue)
    body = client.get(f"/jobs/{job_id}").json()
    assert body["status"] == "failed"
    assert body["result"] is None
    assert body["error"]["code"] == 403


def _use_video_fetcher(fetcher: FakeFetcher) -> None:
    assert jobs._service is not None
    llm, _ = make_llm(reply(json.dumps(DRAFT)))
    jobs._service.video = VideoImporter(llm, VideoConfig(), fetcher=fetcher)


def test_unknown_video_error_fails_with_500_and_keeps_detail(
    setup: tuple[TestClient, Queue],
) -> None:
    client, queue = setup
    _use_video_fetcher(FakeFetcher(VideoExtractError("video fetch failed: Unsupported URL")))
    job_id = client.post("/import", json={"url": SHORT_URL}).json()["job_id"]
    run_worker(queue)
    body = client.get(f"/jobs/{job_id}").json()
    assert body["status"] == "failed"
    assert body["error"] == {"code": 500, "detail": "video fetch failed: Unsupported URL"}


def test_restricted_video_job_is_done_and_blocked(setup: tuple[TestClient, Queue]) -> None:
    client, queue = setup
    _use_video_fetcher(
        FakeFetcher(classify_ytdlp_error("[Instagram] x: This content isn't available to everyone"))
    )
    url = "https://www.instagram.com/reel/C0dEreel/?igsh=abc"
    job_id = client.post("/import", json={"url": url}).json()["job_id"]
    run_worker(queue)
    body = client.get(f"/jobs/{job_id}").json()
    assert body["status"] == "done"
    assert body["result"]["status"] == "blocked"
    assert body["result"]["source_url"] == "https://www.instagram.com/reel/C0dEreel/"
    assert "SOUSBRO_YTDLP_COOKIES" in body["result"]["reason"]


def test_invalid_url_is_rejected_before_queueing(setup: tuple[TestClient, Queue]) -> None:
    client, queue = setup
    assert client.post("/import", json={"url": "notaurl"}).status_code == 400
    assert queue.count == 0


def test_unknown_job_is_404(setup: tuple[TestClient, Queue]) -> None:
    client, _ = setup
    assert client.get("/jobs/does-not-exist").status_code == 404


def test_health(setup: tuple[TestClient, Queue]) -> None:
    client, _ = setup
    assert client.get("/health").json() == {"status": "ok"}
