"""LLM settings from environment variables. No LLM configured = LLM fallback disabled."""

from __future__ import annotations

import os
from collections.abc import Mapping
from dataclasses import dataclass

DEFAULT_TIMEOUT = 60.0


@dataclass(frozen=True)
class LLMConfig:
    base_url: str  # OpenAI-compatible base, e.g. http://localhost:11434/v1
    model: str
    api_key: str | None = None
    timeout: float = DEFAULT_TIMEOUT

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> LLMConfig | None:
        """Read SOUSBRO_LLM_*; None when the LLM isn't configured. Bad values raise ValueError."""
        env = os.environ if env is None else env
        base_url = env.get("SOUSBRO_LLM_BASE_URL", "").strip()
        model = env.get("SOUSBRO_LLM_MODEL", "").strip()
        if not base_url and not model:
            return None
        if not base_url or not model:
            raise ValueError("set both SOUSBRO_LLM_BASE_URL and SOUSBRO_LLM_MODEL, or neither")
        raw_timeout = env.get("SOUSBRO_LLM_TIMEOUT", "").strip()
        try:
            timeout = float(raw_timeout) if raw_timeout else DEFAULT_TIMEOUT
        except ValueError:
            raise ValueError(f"SOUSBRO_LLM_TIMEOUT must be seconds, got {raw_timeout!r}") from None
        if timeout <= 0:
            raise ValueError("SOUSBRO_LLM_TIMEOUT must be > 0")
        return cls(
            base_url=base_url.rstrip("/"),
            model=model,
            api_key=env.get("SOUSBRO_LLM_API_KEY", "").strip() or None,
            timeout=timeout,
        )
