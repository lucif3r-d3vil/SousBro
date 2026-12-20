"""Deterministic ingredient-line parser: raw text -> quantity / quantity_max / unit / item / note.

Rule-based on purpose: scaling depends on these numbers, so the same input must always
give the same output. `raw` is never changed. When a line can't be parsed, the
structured fields stay empty and `item` falls back to the raw text.
"""

from __future__ import annotations

import re
from fractions import Fraction

from sousbro.schema.recipe import Ingredient

# -- units -----------------------------------------------------------------------------

# canonical unit -> aliases (lowercase; matched case-insensitively except the T/t pair)
_UNITS: dict[str, tuple[str, ...]] = {
    # metric
    "mg": ("mg", "milligram", "milligrams"),
    "g": ("g", "gm", "gms", "gr", "gram", "grams", "gramme", "grammes"),
    "kg": ("kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"),
    "ml": ("ml", "mls", "millilitre", "millilitres", "milliliter", "milliliters"),
    "cl": ("cl", "centilitre", "centilitres", "centiliter", "centiliters"),
    "dl": ("dl", "decilitre", "decilitres", "deciliter", "deciliters"),
    "l": ("l", "ltr", "ltrs", "litre", "litres", "liter", "liters"),
    # US / imperial
    "tsp": ("tsp", "tsps", "teaspoon", "teaspoons", "tspn"),
    "tbsp": ("tbsp", "tbsps", "tbs", "tbl", "tablespoon", "tablespoons", "tbspn"),
    "cup": ("cup", "cups", "c"),
    "fl oz": ("fl oz", "fl. oz", "fluid ounce", "fluid ounces"),
    "oz": ("oz", "ounce", "ounces"),
    "lb": ("lb", "lbs", "pound", "pounds"),
    "pint": ("pint", "pints", "pt"),
    "quart": ("quart", "quarts", "qt"),
    "gallon": ("gallon", "gallons", "gal"),
    "stick": ("stick", "sticks"),
    # small amounts
    "pinch": ("pinch", "pinches", "chutki"),
    "dash": ("dash", "dashes"),
    "splash": ("splash", "splashes"),
    "handful": ("handful", "handfuls", "mutthi"),
    "drop": ("drop", "drops"),
    # counts / pieces
    "clove": ("clove", "cloves"),
    "sprig": ("sprig", "sprigs"),
    "bunch": ("bunch", "bunches"),
    "can": ("can", "cans", "tin", "tins"),
    "slice": ("slice", "slices"),
    "piece": ("piece", "pieces"),
    "stalk": ("stalk", "stalks"),
    "head": ("head", "heads"),
    "packet": ("packet", "packets", "pack", "packs", "package", "packages"),
    "inch": ("inch", "inches", "inch piece", "inch pieces"),
    # Indian kitchen measures
    "katori": ("katori", "katoris", "vati"),
    "bowl": ("bowl", "bowls"),
    "glass": ("glass", "glasses"),
    "spoon": ("spoon", "spoons", "chammach", "chamach"),
}

_ALIAS_TO_UNIT = {alias: unit for unit, aliases in _UNITS.items() for alias in aliases}
_ALIASES_BY_LENGTH = sorted(_ALIAS_TO_UNIT, key=len, reverse=True)
_UNIT_RE = re.compile(
    r"(?P<unit>" + "|".join(re.escape(a) for a in [*_ALIASES_BY_LENGTH, "t"]) + r")\.?(?![a-z])",
    re.IGNORECASE,
)
# Indian count words after a number mean "this many", not a unit: "1 no. green chilli",
# "2 nos onions", "3 pcs eggs". "no" needs its dot so "no salt" style text is never touched.
_COUNT_WORD_RE = re.compile(r"(?:no\.|nos\.?|pcs?\.?)(?![a-z])\s*", re.IGNORECASE)
# Units that make sense without a number: "pinch of salt", "handful of coriander".
_UNITLESS_OK = {"pinch", "dash", "splash", "handful"}

# -- numbers ---------------------------------------------------------------------------

_UNICODE_FRACTIONS = {
    "½": "1/2", "⅓": "1/3", "⅔": "2/3", "¼": "1/4", "¾": "3/4", "⅕": "1/5", "⅖": "2/5",
    "⅗": "3/5", "⅘": "4/5", "⅙": "1/6", "⅚": "5/6", "⅛": "1/8", "⅜": "3/8", "⅝": "5/8",
    "⅞": "7/8",
}  # fmt: skip
_WORD_NUMBERS = {
    "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
    "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "half": 0.5,
}  # fmt: skip

_NUM = r"(?:\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)"
_QTY_RE = re.compile(
    rf"^(?P<min>{_NUM})(?:\s*(?:-|\u2013|\u2014|to|or)\s*(?P<max>{_NUM}))?(?![\d/])",
    re.IGNORECASE,
)
_WORD_QTY_RE = re.compile(
    r"^(?P<word>" + "|".join(_WORD_NUMBERS) + r")\s+(?:of\s+)?(?=\S)", re.IGNORECASE
)

# -- notes -----------------------------------------------------------------------------

_TO_TASTE_RE = re.compile(
    r"[,(]?\s*(?:or\s+)?(?P<phrase>to taste|as needed|as required|as per taste|"
    r"according to taste|for garnish(?:ing)?|for serving|to serve|optional)\s*\)?\s*$",
    re.IGNORECASE,
)
_PAREN_RE = re.compile(r"\(([^()]*)\)")
_SIZE_RE = re.compile(
    r"^(?P<size>extra[- ]large|extra[- ]small|small|medium|large|big|jumbo|heaped|heaping|level)"
    r"\s+(?=\S)",
    re.IGNORECASE,
)
# Count units that often come after the item: "1 small garlic clove", "2 celery stalks".
_TRAILING_UNITS = {"clove", "sprig", "stalk", "head", "bunch"}
_CONJUNCTION_RE = re.compile(r"\b(?:or|and)\b", re.IGNORECASE)
_PREP_WORD_RE = re.compile(r"^\w+(?:ed|ly)$", re.IGNORECASE)  # chopped, finely, peeled...


def normalize_fractions(text: str) -> str:
    """'1½' -> '1 1/2', '⅓' -> '1/3', fraction slash -> '/'."""
    text = text.replace("\u2044", "/")
    for char, ascii_frac in _UNICODE_FRACTIONS.items():
        text = re.sub(rf"(\d)\s*{char}", rf"\1 {ascii_frac}", text)
        text = text.replace(char, ascii_frac)
    return text


def _to_number(token: str) -> float | None:
    try:
        return float(sum(Fraction(part) for part in token.split()))
    except (ValueError, ZeroDivisionError):
        return None


def _match_unit(text: str, *, has_quantity: bool) -> tuple[str | None, str]:
    match = _UNIT_RE.match(text)
    if not match:
        return None, text
    alias = match.group("unit")
    # T = tablespoon, t = teaspoon (case matters for these two only).
    unit = "tbsp" if alias == "T" else "tsp" if alias == "t" else _ALIAS_TO_UNIT.get(alias.lower())
    if unit is None or (not has_quantity and unit not in _UNITLESS_OK):
        return None, text
    rest = text[match.end() :].lstrip()
    rest = re.sub(r"^of\s+", "", rest, flags=re.IGNORECASE)
    return unit, rest


def _split_item_and_note(text: str) -> tuple[str, str]:
    """Split "onion, finely chopped" at the first comma, but keep lists together:
    "paprika, sumac, or za'atar" and "salt, pepper and cumin" stay one item."""
    parts = text.split(",")
    for j in range(1, len(parts)):
        part = parts[j].strip()
        words = _CONJUNCTION_RE.sub(" ", part).split()
        # List elements are short and don't end in a preparation word ("peeled",
        # "skin and bones removed"). Only the last word counts: "smoked paprika" is a list item.
        if not words or len(words) > 4 or _PREP_WORD_RE.match(words[-1]):
            break
        # "A, B, or C" (conjunction leads the 3rd+ part) or "A, B and C" (inside the part)
        conj = _CONJUNCTION_RE.search(part)
        if conj and (j >= 2 or conj.start() > 0):
            return ",".join(parts[: j + 1]), ",".join(parts[j + 1 :])
    return parts[0], ",".join(parts[1:])


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip(" ,;-\u2013\u2014:")


def parse_ingredient(raw: str) -> Ingredient:
    """Parse one ingredient line. Never raises for normal text; never drops `raw`."""
    raw = raw.strip()
    text = normalize_fractions(raw).strip().lstrip("-•*▢☐□ ").strip()
    notes: list[str] = []
    taste_note: str | None = None

    # "salt, to taste" / "coriander (optional)"
    taste = _TO_TASTE_RE.search(text)
    if taste and taste.start() > 0:
        taste_note = taste.group("phrase").lower()
        text = text[: taste.start()]

    quantity: float | None = None
    quantity_max: float | None = None
    match = _QTY_RE.match(text)
    if match:
        quantity = _to_number(match.group("min"))
        if match.group("max"):
            quantity_max = _to_number(match.group("max"))
        text = text[match.end() :].lstrip()
    else:
        word = _WORD_QTY_RE.match(text)
        if word:
            candidate_rest = text[word.end() :]
            unit_after, _ = _match_unit(candidate_rest, has_quantity=True)
            is_article = word.group("word").lower() in ("a", "an")
            # "a" / "an" count as 1 only before a unit or size ("a pinch of salt",
            # "a large onion"), not on their own ("a few curry leaves").
            if unit_after or _SIZE_RE.match(candidate_rest) or not is_article:
                quantity = float(_WORD_NUMBERS[word.group("word").lower()])
                text = candidate_rest

    if quantity is None:
        quantity_max = None
    if quantity_max is not None and quantity is not None and quantity_max <= quantity:
        quantity_max = None

    # "1 (14 oz) can tomatoes": size in parentheses before the unit
    leading_paren = re.match(r"^\(([^()]*)\)\s*", text)
    if quantity is not None and leading_paren:
        notes.insert(0, leading_paren.group(1).strip())
        text = text[leading_paren.end() :]

    count_word = _COUNT_WORD_RE.match(text) if quantity is not None else None
    if count_word:
        text = text[count_word.end() :]

    # "1 small garlic clove" / "2 large eggs": the size word becomes a note
    size = _SIZE_RE.match(text) if quantity is not None else None
    if size:
        notes.append(size.group("size").lower())
        text = text[size.end() :]

    unit, text = _match_unit(text, has_quantity=quantity is not None)

    # Parentheses become notes: "onion (about 1 medium)"
    parens = [p.strip() for p in _PAREN_RE.findall(text) if p.strip()]
    text = _PAREN_RE.sub(" ", text)

    # Text after the first comma is a note: "onion, finely chopped"
    item, after_comma = _split_item_and_note(text)
    item = _clean(item)

    # "garlic clove" -> unit clove, item garlic
    if unit is None and quantity is not None:
        head, _, last = item.rpartition(" ")
        trailing, leftover = _match_unit(last, has_quantity=True)
        if head and trailing in _TRAILING_UNITS and not leftover:
            unit, item = trailing, _clean(head)
    notes += [_clean(after_comma), *parens]
    if taste_note:
        notes.append(taste_note)

    if not item:
        return Ingredient(raw=raw, item=raw)
    try:
        return Ingredient(
            raw=raw,
            quantity=quantity,
            quantity_max=quantity_max,
            unit=unit,
            item=item,
            note="; ".join(_clean(n) for n in notes if _clean(n)) or None,
        )
    except ValueError:
        return Ingredient(raw=raw, item=raw)
