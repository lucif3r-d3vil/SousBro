"""RQ worker for import jobs: `python -m sousbro.worker` (reads SOUSBRO_REDIS_URL)."""

from __future__ import annotations

import logging

from redis import Redis
from rq import Worker

from sousbro.jobs import get_service, make_queue, redis_url


def main() -> None:
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s"
    )
    get_service()  # fail fast on bad SOUSBRO_* config, before taking jobs
    connection = Redis.from_url(redis_url())
    Worker([make_queue(connection)], connection=connection).work(with_scheduler=False)


if __name__ == "__main__":
    main()
