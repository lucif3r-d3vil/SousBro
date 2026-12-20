"""Import results: the `result` of a finished job (GET /jobs/{id}) or of POST /import?sync=true."""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field

from sousbro.schema.recipe import Recipe


class ImportOk(BaseModel):
    model_config = ConfigDict(extra="forbid")

    status: Literal["ok"] = "ok"
    recipe: Recipe
    # "llm" and "video" imports are less reliable: the app shows a "check this import" hint.
    extraction_method: Literal["schema", "llm", "video"]


class NeedsLLMFallback(BaseModel):
    """The page has no usable structured recipe data. The LLM path should take over."""

    model_config = ConfigDict(extra="forbid")

    status: Literal["needs_llm_fallback"] = "needs_llm_fallback"
    source_url: str
    reason: str


class Blocked(BaseModel):
    """The site refused the server. The app can fetch the page itself and send the HTML."""

    model_config = ConfigDict(extra="forbid")

    status: Literal["blocked"] = "blocked"
    source_url: str
    http_status: int | None
    reason: str


ImportResult = Annotated[ImportOk | NeedsLLMFallback | Blocked, Field(discriminator="status")]
