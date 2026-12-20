"""RQ job queue for imports. The API enqueues; `python -m sousbro.worker` runs the jobs."""

from __future__ import annotations

import logging
import os
from typing import Any, Literal

from redis import Redis
from rq import Queue, get_current_job
from rq.job import Job, JobStatus

from sousbro.importers.video import VideoExtractError
from sousbro.importers.web import (
    FetchError,
    HtmlTooLargeError,
    InvalidURLError,
    RobotsDisallowedError,
)
from sousbro.service import ImportService

log = logging.getLogger(__name__)

QUEUE_NAME = "imports"
JOB_TIMEOUT_SEC = 5 * 60
RESULT_TTL_SEC = 24 * 60 * 60
DEFAULT_REDIS_URL = "redis://localhost:6379/0"

PublicStatus = Literal["queued", "running", "done", "failed"]

_STATUS_MAP: dict[JobStatus, PublicStatus] = {
    JobStatus.QUEUED: "queued",
    JobStatus.DEFERRED: "queued",
    JobStatus.SCHEDULED: "queued",
    JobStatus.CREATED: "queued",
    JobStatus.STARTED: "running",
    JobStatus.FINISHED: "done",
    JobStatus.FAILED: "failed",
    JobStatus.STOPPED: "failed",
    JobStatus.CANCELED: "failed",
}

# The same codes POST /import?sync=true answers with, kept in the failed job's meta.
_ERROR_CODES: tuple[tuple[type[Exception], int], ...] = (
    (InvalidURLError, 400),
    (RobotsDisallowedError, 403),
    (HtmlTooLargeError, 413),
    (FetchError, 502),
    (VideoExtractError, 500),
)

_service: ImportService | None = None


def redis_url() -> str:
    return os.environ.get("SOUSBRO_REDIS_URL", "").strip() or DEFAULT_REDIS_URL


def get_service() -> ImportService:
    """One ImportService per process (keeps robots.txt cache, rate limits, whisper model)."""
    global _service
    if _service is None:
        _service = ImportService.from_env()
    return _service


def make_queue(connection: Redis) -> Queue:
    return Queue(QUEUE_NAME, connection=connection)


def enqueue_import(queue: Queue, url: str, html: str | None = None) -> Job:
    return queue.enqueue(
        run_import_job,
        url,
        html,
        job_timeout=JOB_TIMEOUT_SEC,
        result_ttl=RESULT_TTL_SEC,
        failure_ttl=RESULT_TTL_SEC,
        ttl=RESULT_TTL_SEC,  # a job still queued after 24h is dropped
        meta={"progress": "queued"},
    )


def run_import_job(url: str, html: str | None = None) -> dict[str, Any]:
    """Runs in the worker. Returns the ImportResult as JSON-ready data."""
    job = get_current_job()

    def progress(message: str) -> None:
        if job is not None:
            job.meta["progress"] = message
            job.save_meta()  # type: ignore[no-untyped-call]

    try:
        result = get_service().run(url, html, progress=progress)
    except Exception as exc:
        known = next((c for cls, c in _ERROR_CODES if isinstance(exc, cls)), None)
        code = known or 500
        if job is not None:
            # Known errors keep their message; anything else stays generic (no internals).
            detail = str(exc) if known else "internal error during import"
            job.meta["error"] = {"code": code, "detail": detail}
            job.meta["progress"] = "failed"
            job.save_meta()  # type: ignore[no-untyped-call]
        raise
    progress("done")
    return result.model_dump(mode="json")


def public_status(job: Job) -> PublicStatus:
    status = job.get_status(refresh=False)
    return _STATUS_MAP.get(status, "queued") if status is not None else "queued"
