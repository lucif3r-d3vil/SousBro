"""FastAPI app. POST /import queues a job (202); GET /jobs/{id} polls it.

POST /import?sync=true runs the import inline and returns the result (tests, quick curl).
No auth yet: run on a trusted LAN or behind a reverse proxy with auth (see README).
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from functools import lru_cache
from typing import Annotated, Any

from fastapi import Depends, FastAPI, HTTPException, Query, Response
from pydantic import BaseModel
from redis import Redis
from redis.exceptions import RedisError
from rq import Queue
from rq.exceptions import NoSuchJobError
from rq.job import Job

from sousbro import jobs
from sousbro.importers.video import VideoExtractError
from sousbro.importers.web import (
    FetchError,
    HtmlTooLargeError,
    InvalidURLError,
    RobotsDisallowedError,
)
from sousbro.schema.result import ImportResult
from sousbro.service import ImportService


def get_service() -> ImportService:
    return jobs.get_service()


@lru_cache(maxsize=1)
def get_queue() -> Queue:
    return jobs.make_queue(Redis.from_url(jobs.redis_url()))


@asynccontextmanager
async def lifespan(_: FastAPI) -> AsyncIterator[None]:
    get_service()  # fail fast on bad SOUSBRO_* config
    yield
    if jobs._service is not None:
        jobs._service.close()


app = FastAPI(title="SousBro import service", version="0.2.0", lifespan=lifespan)


class ImportRequest(BaseModel):
    url: str
    html: str | None = None  # page fetched by the client; skips fetch and robots check


class JobAccepted(BaseModel):
    job_id: str


class JobError(BaseModel):
    code: int  # same meaning as the sync HTTP status: 400, 403, 413, 502 or 500
    detail: str


class JobView(BaseModel):
    job_id: str
    status: jobs.PublicStatus
    progress: str | None = None
    result: ImportResult | None = None
    error: JobError | None = None


ServiceDep = Annotated[ImportService, Depends(get_service)]
QueueDep = Annotated[Queue, Depends(get_queue)]


def _redis_down(exc: RedisError) -> HTTPException:
    return HTTPException(status_code=503, detail=f"job queue unavailable: {type(exc).__name__}")


@app.post(
    "/import",
    response_model=ImportResult | JobAccepted,
    status_code=202,
    responses={200: {"description": "sync=true: the import result"}},
)
def import_recipe(
    body: ImportRequest,
    response: Response,
    service: ServiceDep,
    queue: QueueDep,
    sync: Annotated[bool, Query(description="run inline and return the result")] = False,
) -> Any:
    try:
        url = service.validate(body.url, body.html)
        if sync:
            response.status_code = 200
            return service.run(url, body.html)
    except InvalidURLError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except HtmlTooLargeError as exc:
        raise HTTPException(status_code=413, detail=str(exc)) from exc
    except RobotsDisallowedError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except FetchError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    except VideoExtractError as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    try:
        job = jobs.enqueue_import(queue, url, body.html)
    except RedisError as exc:
        raise _redis_down(exc) from exc
    return JobAccepted(job_id=job.id)


@app.get("/jobs/{job_id}", response_model=JobView)
def get_job(job_id: str, queue: QueueDep) -> JobView:
    try:
        job = Job.fetch(job_id, connection=queue.connection)
        status = jobs.public_status(job)
        result = job.return_value() if status == "done" else None
    except NoSuchJobError as exc:
        raise HTTPException(status_code=404, detail="no such job (or it expired)") from exc
    except RedisError as exc:
        raise _redis_down(exc) from exc
    error = job.meta.get("error")
    if status == "failed" and error is None:
        # timed out, killed or canceled: the job never got to record a reason
        error = {"code": 500, "detail": "import did not finish (timed out or stopped)"}
    return JobView(
        job_id=job.id,
        status=status,
        progress=job.meta.get("progress"),
        result=result,
        error=error if status == "failed" else None,
    )


@app.get("/health")
def health(queue: QueueDep) -> dict[str, str]:
    try:
        queue.connection.ping()
    except RedisError as exc:
        raise _redis_down(exc) from exc
    return {"status": "ok"}
