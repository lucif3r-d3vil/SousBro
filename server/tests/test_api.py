from __future__ import annotations

from collections.abc import Iterator

import httpx
import pytest
from fastapi.testclient import TestClient

from sousbro.api.main import app
from tests.conftest import fixture_html, html_response, override_api

HUMMUS_URL = "https://www.loveandlemons.com/hummus-recipe/"
ABOUT_URL = "https://www.loveandlemons.com/about/"
ROBOTS_URL = "https://www.loveandlemons.com/robots.txt"


@pytest.fixture
def client(make_importer) -> Iterator[TestClient]:  # type: ignore[no-untyped-def]
    importer, _ = make_importer(
        {
            ROBOTS_URL: httpx.Response(200, text="User-agent: *\nDisallow: /private/\n"),
            HUMMUS_URL: html_response("loveandlemons_hummus.html"),
            ABOUT_URL: html_response("loveandlemons_about.html"),
        }
    )
    override_api(importer)
    yield TestClient(app)
    app.dependency_overrides.clear()


def test_import_ok(client: TestClient) -> None:
    resp = client.post("/import?sync=true", json={"url": HUMMUS_URL})
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["recipe"]["title"] == "BEST Hummus"
    assert body["recipe"]["source_url"] == HUMMUS_URL
    assert body["recipe"]["ingredient_groups"][0]["items"][0]["raw"]


def test_import_needs_llm_fallback(client: TestClient) -> None:
    resp = client.post("/import?sync=true", json={"url": ABOUT_URL})
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "needs_llm_fallback"
    assert body["source_url"] == ABOUT_URL
    assert body["reason"]


def test_invalid_url_is_400(client: TestClient) -> None:
    resp = client.post("/import?sync=true", json={"url": "notaurl"})
    assert resp.status_code == 400


def test_robots_disallow_is_403(client: TestClient) -> None:
    resp = client.post("/import?sync=true", json={"url": "https://www.loveandlemons.com/private/x"})
    assert resp.status_code == 403


def test_fetch_failure_is_502(client: TestClient) -> None:
    resp = client.post("/import?sync=true", json={"url": "https://www.loveandlemons.com/missing/"})
    assert resp.status_code == 502


BLOCKED_URL = "https://www.loveandlemons.com/blocked/"


@pytest.fixture
def blocked_client(make_importer) -> Iterator[TestClient]:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({BLOCKED_URL: httpx.Response(403)}, max_bytes=MAX_HTML)
    override_api(importer)
    yield TestClient(app)
    app.dependency_overrides.clear()


MAX_HTML = 2_000_000


def test_blocked_site_is_200_with_blocked_status(blocked_client: TestClient) -> None:
    resp = blocked_client.post("/import?sync=true", json={"url": BLOCKED_URL})
    assert resp.status_code == 200
    assert resp.json() == {
        "status": "blocked",
        "source_url": BLOCKED_URL,
        "http_status": 403,
        "reason": "access denied (likely bot protection) (HTTP 403)",
    }


def test_import_with_html_skips_fetch(blocked_client: TestClient) -> None:
    html = fixture_html("loveandlemons_hummus.html")
    resp = blocked_client.post("/import?sync=true", json={"url": BLOCKED_URL, "html": html})
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["recipe"]["title"] == "BEST Hummus"
    assert body["recipe"]["source_url"] == BLOCKED_URL


def test_import_with_html_invalid_url_is_400(blocked_client: TestClient) -> None:
    resp = blocked_client.post("/import?sync=true", json={"url": "nope", "html": "<html></html>"})
    assert resp.status_code == 400


def test_import_with_oversized_html_is_413(blocked_client: TestClient) -> None:
    resp = blocked_client.post(
        "/import?sync=true", json={"url": BLOCKED_URL, "html": "x" * (MAX_HTML + 1)}
    )
    assert resp.status_code == 413
