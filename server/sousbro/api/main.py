"""FastAPI app. POST /import is synchronous for now; the job queue comes later."""

from __future__ import annotations

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import Depends, FastAPI, HTTPException
from pydantic import BaseModel

from sousbro.importers.web import (
    FetchError,
    HtmlTooLargeError,
    InvalidURLError,
    RobotsDisallowedError,
    WebImporter,
)
from sousbro.llm.client import LLMClient
from sousbro.llm.config import LLMConfig
from sousbro.schema.result import ImportResult

_importer: WebImporter | None = None


def get_importer() -> WebImporter:
    global _importer
    if _importer is None:
        # One per process, so the robots.txt cache and rate limits persist.
        config = LLMConfig.from_env()
        _importer = WebImporter(llm=LLMClient(config) if config else None)
    return _importer


@asynccontextmanager
async def lifespan(_: FastAPI) -> AsyncIterator[None]:
    get_importer()  # fail fast on bad SOUSBRO_LLM_* config
    yield
    if _importer is not None:
        _importer.close()


app = FastAPI(title="SousBro import service", version="0.1.0", lifespan=lifespan)


class ImportRequest(BaseModel):
    url: str
    html: str | None = None  # page fetched by the client; skips fetch and robots check


@app.post("/import", response_model=ImportResult)
def import_recipe(
    body: ImportRequest, importer: Annotated[WebImporter, Depends(get_importer)]
) -> ImportResult:
    try:
        if body.html is not None:
            return importer.import_html(body.url, body.html)
        return importer.import_url(body.url)
    except InvalidURLError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except HtmlTooLargeError as exc:
        raise HTTPException(status_code=413, detail=str(exc)) from exc
    except RobotsDisallowedError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except FetchError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
