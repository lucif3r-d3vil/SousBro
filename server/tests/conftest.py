"""Shared test helpers. Tests never touch the network: all HTTP goes through MockTransport."""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path

import httpx
import pytest

from sousbro.importers.web import WebImporter

FIXTURES = Path(__file__).parent / "fixtures"

Routes = dict[str, httpx.Response | Callable[[httpx.Request], httpx.Response]]


def fixture_html(name: str) -> str:
    return (FIXTURES / name).read_text(encoding="utf-8")


def html_response(name: str) -> httpx.Response:
    return httpx.Response(
        200, headers={"content-type": "text/html; charset=utf-8"}, text=fixture_html(name)
    )


@pytest.fixture
def make_importer() -> Callable[..., tuple[WebImporter, list[httpx.Request]]]:
    """Build a WebImporter whose client serves `routes` (keyed by full URL); others 404."""

    def factory(routes: Routes, **kwargs: object) -> tuple[WebImporter, list[httpx.Request]]:
        seen: list[httpx.Request] = []

        def handler(request: httpx.Request) -> httpx.Response:
            seen.append(request)
            route = routes.get(str(request.url))
            if route is None:
                return httpx.Response(404)
            return route(request) if callable(route) else route

        client = httpx.Client(transport=httpx.MockTransport(handler))
        kwargs.setdefault("min_interval", 0.0)
        return WebImporter(client, **kwargs), seen  # type: ignore[arg-type]

    return factory
