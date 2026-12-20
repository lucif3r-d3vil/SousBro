"""LLM extraction: page text -> Recipe, validated with Pydantic and grounded in the source."""

from __future__ import annotations

import json
import unicodedata
from typing import Annotated, Any

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

from sousbro.llm.client import LLMClient, LLMError
from sousbro.llm.prompts import SYSTEM_PROMPT, retry_message, user_message
from sousbro.postprocess.ingredients import normalize_fractions, parse_ingredient
from sousbro.schema.recipe import IngredientGroup, Recipe, Step
from sousbro.schema.result import NeedsLLMFallback

MAX_UNGROUNDED_RATIO = 0.30
_MAX_ERROR_CHARS = 2000

NonNeg = Annotated[float, Field(ge=0)]
NonNegInt = Annotated[int, Field(ge=0)]
NonEmpty = Annotated[str, Field(min_length=1)]


class DraftGroup(BaseModel):
    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)

    name: str | None = None
    items: list[NonEmpty] = Field(min_length=1)


class RecipeDraft(BaseModel):
    """What the model may fill in. Fields outside this model are ignored, never trusted."""

    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)

    title: NonEmpty
    description: str | None = None
    servings: NonNeg | None = None
    prep_min: NonNegInt | None = None
    cook_min: NonNegInt | None = None
    total_min: NonNegInt | None = None
    ingredient_groups: list[DraftGroup] = Field(min_length=1)
    steps: list[NonEmpty] = Field(default_factory=list)
    tags: list[NonEmpty] = Field(default_factory=list)
    cuisine: str | None = None
    meal_type: str | None = None
    diet: list[NonEmpty] = Field(default_factory=list)
    author: str | None = None
    language: str | None = None
    notes: str | None = None

    @field_validator("steps", "tags", "diet", mode="before")
    @classmethod
    def _null_to_empty(cls, value: Any) -> Any:
        return [] if value is None else value


def normalize_for_match(text: str) -> str:
    """Lowercase, ascii fractions, punctuation -> space, collapsed whitespace."""
    text = unicodedata.normalize("NFKC", normalize_fractions(text)).replace("\u2044", "/").lower()
    text = "".join(" " if unicodedata.category(ch)[0] in "PS" else ch for ch in text)
    return " ".join(text.split())


def _contained(needle: str, haystack_norm: str) -> bool:
    norm = normalize_for_match(needle)
    return bool(norm) and f" {norm} " in f" {haystack_norm} "


def extract_recipe(
    llm: LLMClient,
    page_text: str,
    source_url: str,
    *,
    source_platform: str | None = None,
    grounded: bool = True,
) -> Recipe | NeedsLLMFallback:
    """Ask the LLM for a RecipeDraft, retry once on invalid output, then build a Recipe.

    grounded=True checks ingredient lines and the author against `page_text`
    (video import can turn this off, since transcripts aren't verbatim).
    """

    def fallback(reason: str) -> NeedsLLMFallback:
        return NeedsLLMFallback(source_url=source_url, reason=reason)

    messages = [
        {"role": "system", "content": SYSTEM_PROMPT},
        {"role": "user", "content": user_message(page_text, source_url)},
    ]
    draft: RecipeDraft | None = None
    for attempt in range(2):
        try:
            reply = llm.chat_json(messages)
        except LLMError as exc:
            return fallback(f"LLM error: {exc}")
        try:
            data = json.loads(reply)
            if isinstance(data, dict) and data.get("error") == "no_recipe":
                return fallback("LLM found no recipe in the page")
            draft = RecipeDraft.model_validate(data)
            break
        except (json.JSONDecodeError, ValidationError) as exc:
            error = str(exc)[:_MAX_ERROR_CHARS]
            if attempt == 1:
                return fallback(f"LLM output invalid after retry: {error.splitlines()[0]}")
            messages += [
                {"role": "assistant", "content": reply},
                {"role": "user", "content": retry_message(error)},
            ]
    assert draft is not None

    author = draft.author
    if grounded:
        source_norm = normalize_for_match(page_text)
        lines = [line for group in draft.ingredient_groups for line in group.items]
        missing = [line for line in lines if not _contained(line, source_norm)]
        if len(missing) > MAX_UNGROUNDED_RATIO * len(lines):
            return fallback(
                f"{len(missing)} of {len(lines)} ingredient lines not found in the page text"
            )
        if author and not _contained(author, source_norm):
            author = None

    try:
        return Recipe(
            title=draft.title,
            description=draft.description,
            servings=draft.servings,
            prep_min=draft.prep_min,
            cook_min=draft.cook_min,
            total_min=draft.total_min,
            ingredient_groups=[
                IngredientGroup(name=g.name, items=[parse_ingredient(i) for i in g.items])
                for g in draft.ingredient_groups
            ],
            steps=[Step(text=s) for s in draft.steps],
            tags=draft.tags,
            cuisine=draft.cuisine,
            meal_type=draft.meal_type,
            diet=draft.diet,
            source_url=source_url,
            source_author=author,
            source_platform=source_platform,
            language=draft.language,
            notes=draft.notes,
        )
    except ValidationError as exc:
        return fallback(f"LLM recipe failed validation ({exc.error_count()} errors)")
