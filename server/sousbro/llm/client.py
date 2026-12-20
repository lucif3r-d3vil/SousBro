"""Minimal client for any OpenAI-compatible chat completions API (plain httpx)."""

from __future__ import annotations

import re
from typing import Any

import httpx

from sousbro.llm.config import LLMConfig

_FENCE_RE = re.compile(r"^```[a-zA-Z]*\s*(.*?)\s*```$", re.DOTALL)


class LLMError(Exception):
    """The LLM call failed (network, timeout, HTTP error or unexpected response)."""


def strip_code_fences(text: str) -> str:
    """Remove ```json fences and any chatter around a single JSON object."""
    text = text.strip()
    fenced = _FENCE_RE.match(text)
    if fenced:
        text = fenced.group(1).strip()
    if not text.startswith("{") and "{" in text and "}" in text:
        text = text[text.index("{") : text.rindex("}") + 1]
    return text


class LLMClient:
    def __init__(self, config: LLMConfig, http: httpx.Client | None = None) -> None:
        self.config = config
        self._http = http or httpx.Client(timeout=config.timeout)
        self._json_mode = True  # turned off for good if the provider rejects response_format

    def close(self) -> None:
        self._http.close()

    def chat_json(self, messages: list[dict[str, str]]) -> str:
        """Send a chat request and return the reply text with code fences stripped."""
        payload: dict[str, Any] = {
            "model": self.config.model,
            "messages": messages,
            "temperature": 0,
        }
        if self._json_mode:
            payload["response_format"] = {"type": "json_object"}
        resp = self._post(payload)
        if resp.status_code == 400 and "response_format" in payload:
            # Provider doesn't support JSON mode: fall back to prompt-only JSON.
            self._json_mode = False
            del payload["response_format"]
            resp = self._post(payload)
        if resp.status_code != 200:
            raise LLMError(f"LLM HTTP {resp.status_code}: {resp.text[:200]}")
        try:
            content = resp.json()["choices"][0]["message"]["content"]
        except (ValueError, KeyError, IndexError, TypeError) as exc:
            raise LLMError("unexpected LLM response shape") from exc
        if not isinstance(content, str):
            raise LLMError("LLM reply has no text content")
        return strip_code_fences(content)

    def _post(self, payload: dict[str, Any]) -> httpx.Response:
        headers = {"Content-Type": "application/json"}
        if self.config.api_key:
            headers["Authorization"] = f"Bearer {self.config.api_key}"
        try:
            return self._http.post(
                f"{self.config.base_url}/chat/completions",
                json=payload,
                headers=headers,
                timeout=self.config.timeout,
            )
        except httpx.HTTPError as exc:
            raise LLMError(f"LLM request failed: {exc.__class__.__name__}: {exc}") from exc
