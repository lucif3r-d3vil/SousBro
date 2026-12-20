"""Recipe schema: the JSON contract shared by the server and the app.

Mirrors the "Core data model" in CLAUDE.md and stays close to schema.org/Recipe.
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Annotated
from uuid import UUID, uuid4

from pydantic import BaseModel, ConfigDict, Field, HttpUrl, model_validator

NonNegFloat = Annotated[float, Field(ge=0)]
NonNegInt = Annotated[int, Field(ge=0)]
NonEmptyStr = Annotated[str, Field(min_length=1)]


def _now() -> datetime:
    return datetime.now(UTC)


class _Strict(BaseModel):
    model_config = ConfigDict(
        extra="forbid",
        str_strip_whitespace=True,
        validate_assignment=True,
    )


class Ingredient(_Strict):
    raw: NonEmptyStr  # always kept so a bad parse never loses data
    quantity: NonNegFloat | None = None
    quantity_max: NonNegFloat | None = None  # upper end of a range: "2-3 cloves" -> 2, 3
    unit: str | None = None
    item: NonEmptyStr
    note: str | None = None

    @model_validator(mode="after")
    def _check_range(self) -> Ingredient:
        if self.quantity_max is not None and (
            self.quantity is None or self.quantity_max < self.quantity
        ):
            raise ValueError("quantity_max needs quantity and must be >= quantity")
        return self


class IngredientGroup(_Strict):
    name: str | None = None
    items: list[Ingredient] = Field(min_length=1)


class Step(_Strict):
    text: NonEmptyStr
    timer_sec: NonNegInt | None = None


class Nutrition(_Strict):
    kcal: NonNegFloat | None = None
    protein_g: NonNegFloat | None = None
    carbs_g: NonNegFloat | None = None
    fat_g: NonNegFloat | None = None


class Recipe(_Strict):
    id: UUID = Field(default_factory=uuid4)
    title: NonEmptyStr
    description: str | None = None
    servings: NonNegFloat | None = None
    prep_min: NonNegInt | None = None
    cook_min: NonNegInt | None = None
    total_min: NonNegInt | None = None
    ingredient_groups: list[IngredientGroup] = Field(default_factory=list)
    steps: list[Step] = Field(default_factory=list)
    tags: list[NonEmptyStr] = Field(default_factory=list)
    cuisine: str | None = None
    meal_type: str | None = None
    diet: list[NonEmptyStr] = Field(default_factory=list)
    nutrition: Nutrition | None = None
    image_url: HttpUrl | None = None
    source_url: HttpUrl | None = None
    source_author: str | None = None
    source_platform: str | None = None
    language: str | None = None
    notes: str | None = None
    created_at: datetime = Field(default_factory=_now)
    updated_at: datetime = Field(default_factory=_now)
    deleted_at: datetime | None = None
