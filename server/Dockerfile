# One image for both the API and the RQ worker (compose picks the command).
FROM python:3.12.12-slim-bookworm

COPY --from=ghcr.io/astral-sh/uv:0.13.14 /uv /usr/local/bin/uv

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    PATH=/opt/venv/bin:$PATH \
    PYTHONUNBUFFERED=1

WORKDIR /app
# Dependencies first (cached layer), then the project itself.
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY sousbro ./sousbro
RUN uv sync --frozen --no-dev

# Non-root. ~/.cache holds the downloaded whisper model (a volume in compose).
RUN useradd --create-home --uid 10001 app && mkdir -p /home/app/.cache && chown app /home/app/.cache
USER app
ENV HF_HOME=/home/app/.cache/huggingface

EXPOSE 8000
CMD ["uvicorn", "sousbro.api.main:app", "--host", "0.0.0.0", "--port", "8000"]
