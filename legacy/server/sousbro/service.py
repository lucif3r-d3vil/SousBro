"""Routes an import request to the right importer. One instance per process."""

from __future__ import annotations

from sousbro.importers.video import Progress, VideoConfig, VideoImporter, detect_platform
from sousbro.importers.web import HtmlTooLargeError, WebImporter, validate_url
from sousbro.llm.client import LLMClient
from sousbro.llm.config import LLMConfig
from sousbro.schema.result import Blocked, ImportOk, NeedsLLMFallback


class ImportService:
    def __init__(self, web: WebImporter, video: VideoImporter) -> None:
        self.web = web
        self.video = video

    @classmethod
    def from_env(cls) -> ImportService:
        """Raises ValueError on bad SOUSBRO_* config."""
        config = LLMConfig.from_env()
        llm = LLMClient(config) if config else None  # shared; WebImporter.close() closes it
        return cls(web=WebImporter(llm=llm), video=VideoImporter(llm, VideoConfig.from_env()))

    def close(self) -> None:
        self.web.close()

    def validate(self, url: str, html: str | None = None) -> str:
        """Cheap checks done before queueing: raises InvalidURLError / HtmlTooLargeError."""
        url = validate_url(url)
        if html is not None:
            size = len(html.encode("utf-8"))
            limit = self.web.max_bytes
            if size > limit:
                raise HtmlTooLargeError(f"html too large ({size} bytes > {limit})")
        return url

    def run(
        self, url: str, html: str | None = None, progress: Progress | None = None
    ) -> ImportOk | NeedsLLMFallback | Blocked:
        report = progress or (lambda _msg: None)
        if html is not None:
            report("reading page")
            return self.web.import_html(url, html)
        if detect_platform(url):
            return self.video.import_url(url, progress=report)
        report("fetching page")
        return self.web.import_url(url)
