"""Write a copy of an HTML page with every <script type="application/ld+json"> block removed.

Handy for forcing the LLM fallback on a known recipe page during manual testing:

    uv run python scripts/strip_jsonld.py tests/fixtures/inspiredtaste_hummus.html

writes tests/fixtures/inspiredtaste_hummus-no-jsonld.html (git-ignored). Pass a second
argument to choose the output path. Send the result with a URL on a domain that
recipe-scrapers doesn't know (e.g. https://example.com/...), or its site-specific
HTML scraper may still find the recipe.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

LD_JSON_RE = re.compile(
    r"<script\b[^>]*type\s*=\s*[\"']?application/ld\+json[\"']?[^>]*>.*?</script\s*>",
    re.IGNORECASE | re.DOTALL,
)


def strip_jsonld(html: str) -> tuple[str, int]:
    return LD_JSON_RE.subn("", html)


def main(argv: list[str]) -> int:
    if len(argv) not in (2, 3):
        print(f"usage: {argv[0]} INPUT.html [OUTPUT.html]", file=sys.stderr)
        return 2
    src = Path(argv[1])
    dst = Path(argv[2]) if len(argv) == 3 else src.with_name(f"{src.stem}-no-jsonld.html")
    html, removed = strip_jsonld(src.read_text(encoding="utf-8"))
    dst.write_text(html, encoding="utf-8")
    print(f"removed {removed} ld+json block(s) -> {dst}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
