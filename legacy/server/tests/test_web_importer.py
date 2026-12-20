from __future__ import annotations

import json

import httpx
import pytest
from bs4 import BeautifulSoup

from sousbro.importers.web import (
    FetchError,
    HtmlTooLargeError,
    InvalidURLError,
    RobotsDisallowedError,
    WebImporter,
    looks_like_bot_wall,
    main_text,
    parse_html,
)
from sousbro.llm.client import LLMClient
from sousbro.llm.config import LLMConfig
from sousbro.schema.result import Blocked, ImportOk, NeedsLLMFallback
from tests.conftest import fixture_html, html_response

HUMMUS_URL = "https://www.loveandlemons.com/hummus-recipe/"
FRIED_RICE_URL = "https://minimalistbaker.com/easy-vegan-fried-rice/"
INSPIRED_URL = "https://www.inspiredtaste.net/15938/easy-and-smooth-hummus-recipe/"
ABOUT_URL = "https://www.loveandlemons.com/about/"


def _ok(result: ImportOk | NeedsLLMFallback) -> ImportOk:
    assert isinstance(result, ImportOk), result
    return result


# -- mapping (parse_html) -------------------------------------------------------------


def test_maps_loveandlemons_hummus() -> None:
    recipe = _ok(parse_html(fixture_html("loveandlemons_hummus.html"), HUMMUS_URL)).recipe
    assert recipe.title == "BEST Hummus"
    assert str(recipe.source_url) == HUMMUS_URL
    assert recipe.source_author == "Jeanine Donofrio"
    assert recipe.source_platform == "loveandlemons.com"
    assert recipe.servings == 8
    assert len(recipe.ingredient_groups) == 1
    assert len(recipe.ingredient_groups[0].items) == 9
    assert len(recipe.steps) == 2


def test_maps_minimalistbaker_groups_and_nutrition() -> None:
    recipe = _ok(parse_html(fixture_html("minimalistbaker_fried_rice.html"), FRIED_RICE_URL)).recipe
    assert recipe.title == "Easy Vegan Fried Rice"
    assert [g.name for g in recipe.ingredient_groups] == ["RICE + VEGETABLES", "SAUCE"]
    assert [len(g.items) for g in recipe.ingredient_groups] == [6, 6]
    assert len(recipe.steps) == 10
    assert recipe.servings == 4
    assert recipe.nutrition is not None
    assert recipe.nutrition.kcal == 321
    assert recipe.nutrition.protein_g == 13.5
    assert recipe.nutrition.carbs_g == 48.7
    assert recipe.nutrition.fat_g == 8.2


def test_maps_inspiredtaste_non_serving_yield_to_note() -> None:
    recipe = _ok(parse_html(fixture_html("inspiredtaste_hummus.html"), INSPIRED_URL)).recipe
    assert recipe.title.startswith("Easy Hummus")
    assert recipe.source_author == "Joanne Gallagher"
    assert recipe.total_min == 10
    assert recipe.servings is None
    assert recipe.notes == "Yield: 6 cups"
    assert recipe.image_url is not None


@pytest.mark.parametrize(
    ("fixture", "url"),
    [
        ("loveandlemons_hummus.html", HUMMUS_URL),
        ("minimalistbaker_fried_rice.html", FRIED_RICE_URL),
        ("inspiredtaste_hummus.html", INSPIRED_URL),
    ],
)
def test_every_ingredient_keeps_raw_text(fixture: str, url: str) -> None:
    recipe = _ok(parse_html(fixture_html(fixture), url)).recipe
    for group in recipe.ingredient_groups:
        for ing in group.items:
            assert ing.raw  # raw is always kept, whatever the parser does
            assert ing.item


def test_page_without_recipe_needs_llm_fallback() -> None:
    result = parse_html(fixture_html("loveandlemons_about.html"), ABOUT_URL)
    assert isinstance(result, NeedsLLMFallback)
    assert result.status == "needs_llm_fallback"
    assert result.source_url == ABOUT_URL
    assert result.reason  # "no recipe schema" or "no title", depending on the scraper


# -- fetching (WebImporter with MockTransport) ----------------------------------------


def test_import_url_end_to_end(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, seen = make_importer({HUMMUS_URL: html_response("loveandlemons_hummus.html")})
    result = _ok(importer.import_url(HUMMUS_URL))
    assert result.recipe.title == "BEST Hummus"
    assert seen[0].headers["user-agent"].startswith("SousBro/")


def test_robots_txt_is_cached_per_host(make_importer) -> None:  # type: ignore[no-untyped-def]
    robots = httpx.Response(200, text="User-agent: *\nAllow: /\n")
    importer, seen = make_importer(
        {
            "https://www.loveandlemons.com/robots.txt": robots,
            HUMMUS_URL: html_response("loveandlemons_hummus.html"),
        }
    )
    importer.import_url(HUMMUS_URL)
    importer.import_url(HUMMUS_URL)
    robots_hits = [r for r in seen if r.url.path == "/robots.txt"]
    assert len(robots_hits) == 1


def test_robots_disallow_blocks_fetch(make_importer) -> None:  # type: ignore[no-untyped-def]
    robots = httpx.Response(200, text="User-agent: *\nDisallow: /\n")
    importer, seen = make_importer({"https://www.loveandlemons.com/robots.txt": robots})
    with pytest.raises(RobotsDisallowedError):
        importer.import_url(HUMMUS_URL)
    assert all(r.url.path == "/robots.txt" for r in seen)


def test_robots_5xx_is_treated_as_disallow(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({"https://www.loveandlemons.com/robots.txt": httpx.Response(503)})
    with pytest.raises(RobotsDisallowedError):
        importer.import_url(HUMMUS_URL)


def test_follows_redirect_and_records_final_url(make_importer) -> None:  # type: ignore[no-untyped-def]
    short = "https://example.test/r/hummus"
    importer, _ = make_importer(
        {
            short: httpx.Response(301, headers={"location": HUMMUS_URL}),
            HUMMUS_URL: html_response("loveandlemons_hummus.html"),
        }
    )
    result = _ok(importer.import_url(short))
    assert str(result.recipe.source_url) == HUMMUS_URL


def test_size_limit(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer(
        {HUMMUS_URL: html_response("loveandlemons_hummus.html")}, max_bytes=10_000
    )
    with pytest.raises(FetchError, match="too large"):
        importer.import_url(HUMMUS_URL)


def test_http_error_status(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({})
    with pytest.raises(FetchError, match="HTTP 404"):
        importer.import_url(HUMMUS_URL)


def test_non_html_is_rejected(make_importer) -> None:  # type: ignore[no-untyped-def]
    pdf = httpx.Response(200, headers={"content-type": "application/pdf"}, content=b"%PDF")
    importer, _ = make_importer({HUMMUS_URL: pdf})
    with pytest.raises(FetchError, match="not an HTML page"):
        importer.import_url(HUMMUS_URL)


def test_network_error_becomes_fetch_error(make_importer) -> None:  # type: ignore[no-untyped-def]
    def boom(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("refused", request=request)

    importer, _ = make_importer({HUMMUS_URL: boom})
    with pytest.raises(FetchError, match="could not fetch"):
        importer.import_url(HUMMUS_URL)


def test_rate_limit_waits_between_requests_to_same_host() -> None:
    sleeps: list[float] = []
    client = httpx.Client(transport=httpx.MockTransport(lambda r: httpx.Response(404)))
    importer = WebImporter(client, min_interval=1.0, clock=lambda: 100.0, sleep=sleeps.append)
    importer._wait_turn(HUMMUS_URL)
    importer._wait_turn(HUMMUS_URL)
    importer._wait_turn(FRIED_RICE_URL)  # different host: no wait
    assert sleeps == [1.0]


@pytest.mark.parametrize("url", ["", "not a url", "ftp://example.com/x", "file:///etc/passwd"])
def test_invalid_urls(url: str) -> None:
    importer = WebImporter(
        httpx.Client(transport=httpx.MockTransport(lambda r: httpx.Response(500)))
    )
    with pytest.raises(InvalidURLError):
        importer.import_url(url)


# -- blocked sites ----------------------------------------------------------------------

CF_CHALLENGE = (
    "<html><head><title>Just a moment...</title></head>"
    "<body><script>window._cf_chl_opt={}</script></body></html>"
)


@pytest.mark.parametrize("status", [401, 402, 403, 429])
def test_blocking_statuses_return_blocked(make_importer, status: int) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({HUMMUS_URL: httpx.Response(status)})
    result = importer.import_url(HUMMUS_URL)
    assert isinstance(result, Blocked)
    assert result.status == "blocked"
    assert result.http_status == status
    assert result.source_url == HUMMUS_URL
    assert f"HTTP {status}" in result.reason


def test_cloudflare_challenge_header_is_blocked(make_importer) -> None:  # type: ignore[no-untyped-def]
    resp = httpx.Response(503, headers={"cf-mitigated": "challenge"}, text=CF_CHALLENGE)
    importer, _ = make_importer({HUMMUS_URL: resp})
    result = importer.import_url(HUMMUS_URL)
    assert isinstance(result, Blocked)
    assert result.http_status == 503


def test_bot_wall_page_with_200_is_blocked(make_importer) -> None:  # type: ignore[no-untyped-def]
    resp = httpx.Response(200, headers={"content-type": "text/html"}, text=CF_CHALLENGE)
    importer, _ = make_importer({HUMMUS_URL: resp})
    result = importer.import_url(HUMMUS_URL)
    assert isinstance(result, Blocked)
    assert result.http_status == 200
    assert result.reason == "bot-wall page"


def test_blocked_after_redirect_reports_final_url(make_importer) -> None:  # type: ignore[no-untyped-def]
    short = "https://example.test/r/hummus"
    importer, _ = make_importer(
        {
            short: httpx.Response(302, headers={"location": HUMMUS_URL}),
            HUMMUS_URL: httpx.Response(403),
        }
    )
    result = importer.import_url(short)
    assert isinstance(result, Blocked)
    assert result.source_url == HUMMUS_URL


def test_plain_5xx_is_still_fetch_error(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({HUMMUS_URL: httpx.Response(503)})
    with pytest.raises(FetchError, match="HTTP 503"):
        importer.import_url(HUMMUS_URL)


def test_timeout_is_fetch_error(make_importer) -> None:  # type: ignore[no-untyped-def]
    def slow(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("timed out", request=request)

    importer, _ = make_importer({HUMMUS_URL: slow})
    with pytest.raises(FetchError, match="could not fetch"):
        importer.import_url(HUMMUS_URL)


def test_normal_page_without_recipe_is_not_flagged_as_bot_wall() -> None:
    assert not looks_like_bot_wall(fixture_html("loveandlemons_about.html"))


# -- client-supplied HTML ----------------------------------------------------------------


def test_import_html_skips_network(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, seen = make_importer({})
    result = importer.import_html(FRIED_RICE_URL, fixture_html("minimalistbaker_fried_rice.html"))
    recipe = _ok(result).recipe
    assert recipe.title == "Easy Vegan Fried Rice"
    assert str(recipe.source_url) == FRIED_RICE_URL
    assert seen == []  # no fetch, no robots.txt


def test_import_html_without_recipe_needs_fallback(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({})
    result = importer.import_html(ABOUT_URL, fixture_html("loveandlemons_about.html"))
    assert isinstance(result, NeedsLLMFallback)


def test_import_html_bot_wall_is_blocked(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({})
    result = importer.import_html(HUMMUS_URL, CF_CHALLENGE)
    assert isinstance(result, Blocked)
    assert result.http_status is None


def test_import_html_size_limit(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({}, max_bytes=1_000)
    with pytest.raises(HtmlTooLargeError):
        importer.import_html(HUMMUS_URL, "x" * 1_001)


def test_import_html_validates_url(make_importer) -> None:  # type: ignore[no-untyped-def]
    importer, _ = make_importer({})
    with pytest.raises(InvalidURLError):
        importer.import_html("notaurl", "<html></html>")


# -- LLM fallback ----------------------------------------------------------------------

LLM_PAGE = """<html><head><title>Dal Tadka</title>
<meta property="og:image" content="/img/dal.jpg"></head><body>
<header><nav>Home | Recipes | Shop</nav></header>
<article><h1>Dal Tadka</h1><p>A weeknight dal from my grandmother. Serves 4.</p>
<ul><li>1 katori toor dal</li><li>2-3 green chillies, slit</li><li>Salt to taste</li></ul>
<p>Pressure cook the dal, then temper with ghee and chillies. This takes a while to get right
but it is worth it every single time, trust me on this one.</p></article>
<footer>© Blog</footer><script>track()</script></body></html>"""
LLM_URL = "https://blog.example/dal-tadka"
LLM_DRAFT = {
    "title": "Dal Tadka",
    "ingredient_groups": [
        {"items": ["1 katori toor dal", "2-3 green chillies, slit", "Salt to taste"]}
    ],
    "steps": ["Pressure cook the dal, then temper with ghee and chillies."],
}


def _fake_llm(*contents: str) -> tuple[LLMClient, list[httpx.Request]]:
    queue = list(contents)
    seen: list[httpx.Request] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        return httpx.Response(200, json={"choices": [{"message": {"content": queue.pop(0)}}]})

    config = LLMConfig(base_url="http://llm.test/v1", model="m")
    return LLMClient(config, http=httpx.Client(transport=httpx.MockTransport(handler))), seen


def test_main_text_strips_chrome_and_keeps_content() -> None:
    text = main_text(BeautifulSoup(LLM_PAGE, "html.parser"))
    assert "1 katori toor dal" in text
    assert "Home | Recipes" not in text and "track()" not in text and "© Blog" not in text


def test_main_text_is_capped() -> None:
    soup = BeautifulSoup(fixture_html("loveandlemons_about.html"), "html.parser")
    text = main_text(soup, max_chars=500)
    assert 0 < len(text) <= 500


def test_llm_fallback_returns_ok_with_llm_method(make_importer) -> None:  # type: ignore[no-untyped-def]
    llm, llm_calls = _fake_llm(json.dumps(LLM_DRAFT))
    page = httpx.Response(200, headers={"content-type": "text/html"}, text=LLM_PAGE)
    importer, _ = make_importer({LLM_URL: page}, llm=llm)
    result = _ok(importer.import_url(LLM_URL))
    assert result.extraction_method == "llm"
    assert str(result.recipe.source_url) == LLM_URL
    assert str(result.recipe.image_url) == "https://blog.example/img/dal.jpg"
    assert result.recipe.source_platform == "blog.example"
    assert result.recipe.ingredient_groups[0].items[0].unit == "katori"
    assert "Home | Recipes" not in json.loads(llm_calls[0].content)["messages"][1]["content"]


def test_schema_pages_do_not_call_llm(make_importer) -> None:  # type: ignore[no-untyped-def]
    llm, llm_calls = _fake_llm()
    importer, _ = make_importer({}, llm=llm)
    result = _ok(importer.import_html(HUMMUS_URL, fixture_html("loveandlemons_hummus.html")))
    assert result.extraction_method == "schema"
    assert llm_calls == []


def test_bot_wall_is_never_sent_to_llm(make_importer) -> None:  # type: ignore[no-untyped-def]
    llm, llm_calls = _fake_llm()
    importer, _ = make_importer({}, llm=llm)
    assert isinstance(importer.import_html(HUMMUS_URL, CF_CHALLENGE), Blocked)
    assert llm_calls == []


def test_llm_failure_returns_needs_llm_fallback(make_importer) -> None:  # type: ignore[no-untyped-def]
    llm, _ = _fake_llm("nope", "still nope")
    importer, _ = make_importer({}, llm=llm)
    result = importer.import_html(LLM_URL, LLM_PAGE)
    assert isinstance(result, NeedsLLMFallback)
    assert "invalid after retry" in result.reason
