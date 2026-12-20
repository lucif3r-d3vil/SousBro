"""Web importer: fetch a recipe page and map its schema.org data to a Recipe.

Pipeline: validate URL -> robots.txt check -> polite fetch (timeout, size cap,
per-host rate limit) -> recipe-scrapers `scrape_html` -> Recipe.
No structured data -> NeedsLLMFallback (the LLM path comes later).
"""

from __future__ import annotations

import re
import threading
import time
import urllib.robotparser
from collections.abc import Callable
from typing import Any
from urllib.parse import urljoin, urlsplit

import httpx
from bs4 import BeautifulSoup
from pydantic import ValidationError
from recipe_scrapers import scrape_html

from sousbro.llm.client import LLMClient
from sousbro.llm.extract import extract_recipe
from sousbro.postprocess.ingredients import parse_ingredient
from sousbro.schema.recipe import IngredientGroup, Nutrition, Recipe, Step
from sousbro.schema.result import Blocked, ImportOk, NeedsLLMFallback

USER_AGENT = "SousBro/0.1 (self-hosted recipe saver)"
ROBOTS_AGENT = "SousBro"
DEFAULT_TIMEOUT = httpx.Timeout(15.0, connect=5.0)
MAX_PAGE_BYTES = 5 * 1024 * 1024
MAX_ROBOTS_BYTES = 512 * 1024
MAX_REDIRECTS = 5
MIN_INTERVAL_PER_HOST = 1.0  # seconds between requests to the same host
HTML_TYPES = ("text/html", "application/xhtml+xml")
BLOCKED_STATUSES = frozenset({401, 402, 403, 429})
# Distinctive markers of bot-wall / challenge pages (checked only when no recipe was found).
BOT_WALL_MARKERS = (
    "<title>just a moment...</title>",  # Cloudflare challenge
    "window._cf_chl_opt",  # Cloudflare challenge
    "attention required! | cloudflare",  # Cloudflare block
    "captcha-delivery.com",  # DataDome
    "_incapsula_resource",  # Imperva
    "px-captcha",  # HUMAN / PerimeterX
)


class WebImportError(Exception):
    """Base class for web import failures."""


class InvalidURLError(WebImportError):
    """The URL isn't an absolute http(s) URL."""


class RobotsDisallowedError(WebImportError):
    """robots.txt doesn't allow us to fetch this URL."""


class FetchError(WebImportError):
    """Network error, timeout, bad status, too large or not HTML."""


class HtmlTooLargeError(WebImportError):
    """Client-supplied HTML is over the size limit."""


class BlockedError(WebImportError):
    """The site refused us (auth, paywall, rate limit or bot protection)."""

    def __init__(self, url: str, http_status: int | None, reason: str) -> None:
        super().__init__(reason)
        self.url = url
        self.http_status = http_status
        self.reason = reason


def validate_url(url: str) -> str:
    url = url.strip()
    parts = urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname:
        raise InvalidURLError(f"not an absolute http(s) URL: {url!r}")
    return url


class WebImporter:
    def __init__(
        self,
        client: httpx.Client | None = None,
        *,
        max_bytes: int = MAX_PAGE_BYTES,
        min_interval: float = MIN_INTERVAL_PER_HOST,
        clock: Callable[[], float] = time.monotonic,
        sleep: Callable[[float], None] = time.sleep,
        llm: LLMClient | None = None,
    ) -> None:
        self._client = client or httpx.Client(timeout=DEFAULT_TIMEOUT)
        self._client.headers["User-Agent"] = USER_AGENT
        self._max_bytes = max_bytes
        self._min_interval = min_interval
        self._clock = clock
        self._sleep = sleep
        self._llm = llm
        self._lock = threading.Lock()
        self._robots: dict[str, urllib.robotparser.RobotFileParser] = {}
        self._next_slot: dict[str, float] = {}

    @property
    def max_bytes(self) -> int:
        return self._max_bytes

    def close(self) -> None:
        self._client.close()
        if self._llm is not None:
            self._llm.close()

    # -- public ---------------------------------------------------------------

    def import_url(self, url: str) -> ImportOk | NeedsLLMFallback | Blocked:
        url = validate_url(url)
        try:
            final_url, html = self.fetch(url)
        except BlockedError as exc:
            return Blocked(source_url=exc.url, http_status=exc.http_status, reason=exc.reason)
        return self._map(html, final_url, http_status=200)

    def import_html(self, url: str, html: str) -> ImportOk | NeedsLLMFallback | Blocked:
        """Map HTML fetched elsewhere (e.g. by the app). No fetch, no robots check."""
        url = validate_url(url)
        size = len(html.encode("utf-8"))
        if size > self._max_bytes:
            raise HtmlTooLargeError(f"html too large ({size} bytes > {self._max_bytes})")
        return self._map(html, url, http_status=None)

    def fetch(self, url: str) -> tuple[str, str]:
        """Return (final_url, html). Follows redirects and checks robots.txt on each hop."""
        for _ in range(MAX_REDIRECTS + 1):
            self._check_robots(url)
            self._wait_turn(url)
            try:
                with self._client.stream("GET", url, follow_redirects=False) as resp:
                    if resp.is_redirect:
                        location = resp.headers.get("location", "")
                        url = validate_url(urljoin(url, location))
                        continue
                    if resp.status_code != 200:
                        _raise_if_blocked(resp, url)
                        raise FetchError(f"HTTP {resp.status_code} from {url}")
                    ctype = resp.headers.get("content-type", "").split(";")[0].strip().lower()
                    if ctype and ctype not in HTML_TYPES:
                        raise FetchError(f"not an HTML page ({ctype})")
                    body = self._read_capped(resp, self._max_bytes)
                    encoding = resp.charset_encoding or "utf-8"
            except httpx.HTTPError as exc:
                raise FetchError(f"could not fetch {url}: {exc}") from exc
            return url, body.decode(encoding, errors="replace")
        raise FetchError(f"too many redirects (> {MAX_REDIRECTS})")

    def _map(
        self, html: str, url: str, *, http_status: int | None
    ) -> ImportOk | NeedsLLMFallback | Blocked:
        """schema.org first; bot walls are blocked; otherwise the LLM fallback, if configured."""
        result = parse_html(html, url)
        if isinstance(result, ImportOk):
            return result
        if looks_like_bot_wall(html):
            return Blocked(source_url=url, http_status=http_status, reason="bot-wall page")
        if self._llm is None:
            return result
        soup = BeautifulSoup(html, "html.parser")
        image = _og_image(soup, url)
        text = main_text(soup)
        if not text:
            return NeedsLLMFallback(source_url=url, reason="page has no readable text")
        recipe = extract_recipe(self._llm, text, url, source_platform=_host(url))
        if isinstance(recipe, NeedsLLMFallback):
            return recipe
        if image:
            recipe.image_url = image  # type: ignore[assignment]  # validated on assignment
        return ImportOk(recipe=recipe, extraction_method="llm")

    # -- politeness -------------------------------------------------------------

    def _check_robots(self, url: str) -> None:
        parts = urlsplit(url)
        origin = f"{parts.scheme}://{parts.netloc}"
        with self._lock:
            parser = self._robots.get(origin)
        if parser is None:
            parser = self._load_robots(origin)
        if not parser.can_fetch(ROBOTS_AGENT, url):
            raise RobotsDisallowedError(f"robots.txt disallows {url}")

    def _load_robots(self, origin: str) -> urllib.robotparser.RobotFileParser:
        """Fetch and cache robots.txt (RFC 9309: 4xx = allow all, 5xx/unreachable = disallow)."""
        robots_url = f"{origin}/robots.txt"
        parser = urllib.robotparser.RobotFileParser(robots_url)
        self._wait_turn(robots_url)
        try:
            with self._client.stream("GET", robots_url, follow_redirects=True) as resp:
                if resp.status_code >= 500:
                    raise RobotsDisallowedError(f"robots.txt unavailable ({resp.status_code})")
                if resp.status_code >= 400:
                    parser.parse([])  # no robots.txt: everything allowed
                else:
                    text = self._read_capped(resp, MAX_ROBOTS_BYTES, truncate=True)
                    parser.parse(text.decode("utf-8", errors="replace").splitlines())
        except httpx.HTTPError as exc:
            # Not cached: a transient failure shouldn't block the host for the process lifetime.
            raise RobotsDisallowedError(f"robots.txt unreachable: {exc}") from exc
        with self._lock:
            self._robots[origin] = parser
        return parser

    def _wait_turn(self, url: str) -> None:
        host = urlsplit(url).netloc
        with self._lock:
            now = self._clock()
            slot = max(now, self._next_slot.get(host, now))
            self._next_slot[host] = slot + self._min_interval
        if slot > now:
            self._sleep(slot - now)

    @staticmethod
    def _read_capped(resp: httpx.Response, limit: int, *, truncate: bool = False) -> bytes:
        declared = resp.headers.get("content-length")
        if not truncate and declared and declared.isdigit() and int(declared) > limit:
            raise FetchError(f"page too large ({declared} bytes > {limit})")
        buf = bytearray()
        for chunk in resp.iter_bytes():
            buf.extend(chunk)
            if len(buf) > limit:
                if truncate:
                    return bytes(buf[:limit])
                raise FetchError(f"page too large (> {limit} bytes)")
        return bytes(buf)


# -- mapping ------------------------------------------------------------------------


def _raise_if_blocked(resp: httpx.Response, url: str) -> None:
    status = resp.status_code
    if resp.headers.get("cf-mitigated", "").lower() == "challenge":
        raise BlockedError(url, status, f"bot protection challenge (HTTP {status})")
    if status in BLOCKED_STATUSES:
        reason = {
            401: "login required",
            402: "paywall",
            403: "access denied (likely bot protection)",
            429: "rate limited by the site",
        }[status]
        raise BlockedError(url, status, f"{reason} (HTTP {status})")


def looks_like_bot_wall(html: str) -> bool:
    head = html[:200_000].lower()
    return any(marker in head for marker in BOT_WALL_MARKERS)


MAX_LLM_TEXT_CHARS = 12_000
_NOISE_TAGS = ("script", "style", "noscript", "svg", "nav", "aside", "form", "iframe", "button")
_NOISE_SELECTORS = (
    "body > header, body > footer, [role=banner], [role=navigation], [role=contentinfo]"
)
_MAIN_SELECTORS = (
    '[itemtype*="schema.org/Recipe"]',
    ".wprm-recipe-container",
    ".tasty-recipes",
    "article",
    "main",
    '[role="main"]',
)


def main_text(soup: BeautifulSoup, max_chars: int = MAX_LLM_TEXT_CHARS) -> str:
    """Strip a page to its readable main text for the LLM (mutates `soup`)."""
    for tag in soup(_NOISE_TAGS):
        tag.decompose()
    for tag in soup.select(_NOISE_SELECTORS):
        tag.decompose()
    title = soup.title.get_text(" ", strip=True) if soup.title else ""
    root = soup.body or soup
    for selector in _MAIN_SELECTORS:
        candidate = soup.select_one(selector)
        if candidate and len(candidate.get_text(strip=True)) >= 200:
            root = candidate
            break
    lines = (" ".join(line.split()) for line in root.get_text("\n").splitlines())
    text = "\n".join(line for line in lines if line)
    if title and title not in text[:500]:
        text = f"{title}\n{text}"
    return text[:max_chars]


def _og_image(soup: BeautifulSoup, base: str) -> str | None:
    tag = soup.find("meta", attrs={"property": "og:image"})
    content = tag.get("content") if tag else None
    return _http_url(content, base=base)


def parse_html(html: str, url: str) -> ImportOk | NeedsLLMFallback:
    """Map schema.org recipe data in `html` to a Recipe, or ask for the LLM fallback."""
    try:
        scraper = scrape_html(html, org_url=url, supported_only=False)
    except Exception as exc:  # recipe-scrapers raises many exception types
        return NeedsLLMFallback(
            source_url=url, reason=f"no recipe schema found ({exc.__class__.__name__})"
        )

    title = _text(_safe(scraper.title))
    groups = _ingredient_groups(scraper)
    if not title or not groups:
        missing = "title" if not title else "ingredients"
        return NeedsLLMFallback(source_url=url, reason=f"structured data has no {missing}")

    servings, yield_note = _servings(_safe(scraper.yields))
    try:
        recipe = Recipe(
            title=title,
            description=_text(_safe(scraper.description)),
            servings=servings,
            prep_min=_minutes(_safe(scraper.prep_time)),
            cook_min=_minutes(_safe(scraper.cook_time)),
            total_min=_minutes(_safe(scraper.total_time)),
            ingredient_groups=groups,
            steps=[Step(text=s) for s in _strings(_safe(scraper.instructions_list))],
            tags=_dedupe(_strings(_safe(scraper.keywords))),
            cuisine=_text(_safe(scraper.cuisine)),
            meal_type=_text(_safe(scraper.category)),
            diet=_dedupe([_diet(d) for d in _strings(_safe(scraper.dietary_restrictions))]),
            nutrition=_nutrition(_safe(scraper.nutrients)),
            image_url=_http_url(_safe(scraper.image), base=url),
            source_url=url,
            source_author=_text(_safe(scraper.author)),
            source_platform=_host(url),
            language=_text(_safe(scraper.language)),
            notes=yield_note,
        )
    except ValidationError as exc:
        return NeedsLLMFallback(
            source_url=url, reason=f"structured data failed validation ({exc.error_count()} errors)"
        )
    return ImportOk(recipe=recipe, extraction_method="schema")


def _safe(fn: Callable[[], Any]) -> Any:
    """recipe-scrapers raises when a field is missing; treat that as None."""
    try:
        return fn()
    except Exception:
        return None


def _text(value: Any) -> str | None:
    if isinstance(value, str) and value.strip():
        return value.strip()
    return None


def _strings(value: Any) -> list[str]:
    if isinstance(value, str):
        value = value.split(",")
    if not isinstance(value, list):
        return []
    return [s.strip() for s in value if isinstance(s, str) and s.strip()]


def _dedupe(items: list[str]) -> list[str]:
    seen: set[str] = set()
    out = []
    for item in items:
        if item.lower() not in seen:
            seen.add(item.lower())
            out.append(item)
    return out


def _ingredient_groups(scraper: Any) -> list[IngredientGroup]:
    groups: list[IngredientGroup] = []
    for group in _safe(scraper.ingredient_groups) or []:
        items = [parse_ingredient(r) for r in _strings(getattr(group, "ingredients", None))]
        if items:
            groups.append(IngredientGroup(name=_text(getattr(group, "purpose", None)), items=items))
    if not groups:
        items = [parse_ingredient(r) for r in _strings(_safe(scraper.ingredients))]
        if items:
            groups.append(IngredientGroup(items=items))
    return groups


_SERVINGS_RE = re.compile(r"^(\d+(?:\.\d+)?)\s*(?:servings?|serves|people|portions?)?$", re.I)
_NUMBER_RE = re.compile(r"\d+(?:\.\d+)?")


def _servings(yields: Any) -> tuple[float | None, str | None]:
    """'4 servings' -> (4, None). Other yields ('6 cups') are kept as a note."""
    text = _text(yields)
    if text is None:
        return None, None
    match = _SERVINGS_RE.match(text)
    if match:
        return float(match.group(1)), None
    return None, f"Yield: {text}"


def _minutes(value: Any) -> int | None:
    if isinstance(value, int | float) and not isinstance(value, bool) and value >= 0:
        return int(value)
    return None


def _number(value: Any) -> float | None:
    if isinstance(value, int | float) and not isinstance(value, bool):
        return float(value) if value >= 0 else None
    if isinstance(value, str):
        match = _NUMBER_RE.search(value.replace(",", ""))
        return float(match.group()) if match else None
    return None


def _nutrition(nutrients: Any) -> Nutrition | None:
    if not isinstance(nutrients, dict):
        return None
    nutrition = Nutrition(
        kcal=_number(nutrients.get("calories")),
        protein_g=_number(nutrients.get("proteinContent")),
        carbs_g=_number(nutrients.get("carbohydrateContent")),
        fat_g=_number(nutrients.get("fatContent")),
    )
    return nutrition if nutrition.model_dump(exclude_none=True) else None


def _diet(value: str) -> str:
    """'https://schema.org/VeganDiet' -> 'Vegan'."""
    name = value.rstrip("/").rsplit("/", 1)[-1]
    return name.removesuffix("Diet") or name


def _http_url(value: Any, *, base: str) -> str | None:
    text = _text(value)
    if text is None:
        return None
    absolute = urljoin(base, text)
    return absolute if urlsplit(absolute).scheme in ("http", "https") else None


def _host(url: str) -> str | None:
    host = urlsplit(url).hostname
    return host.removeprefix("www.") if host else None
