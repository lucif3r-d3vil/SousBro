"""Video importer tests. No network and no whisper: yt-dlp and the transcriber are faked."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from sousbro.importers.video import (
    LoginRequiredError,
    VideoConfig,
    VideoImporter,
    caption_has_ingredients,
    detect_platform,
)
from sousbro.importers.web import FetchError
from sousbro.llm.client import LLMClient
from tests.conftest import FIXTURES
from tests.test_llm import DRAFT, make_llm, reply

SHORT_URL = "https://www.youtube.com/shorts/abcDEF12345"
REEL_URL = "https://www.instagram.com/reel/C0dEreel/"
TRANSCRIPT = "Today one katori toor dal, two or three green chillies and half a teaspoon turmeric."


def info(name: str, **changes: Any) -> dict[str, Any]:
    data: dict[str, Any] = json.loads((FIXTURES / name).read_text(encoding="utf-8"))
    data.update(changes)
    return data


class FakeFetcher:
    def __init__(
        self, meta: dict[str, Any] | Exception, download_error: Exception | None = None
    ) -> None:
        self.meta = meta
        self.download_error = download_error
        self.downloads: list[Path] = []

    def extract_info(self, url: str) -> dict[str, Any]:
        if isinstance(self.meta, Exception):
            raise self.meta
        return self.meta

    def download_audio(self, url: str, dest_dir: Path) -> Path:
        if self.download_error:
            raise self.download_error
        path = dest_dir / "audio.m4a"
        path.write_bytes(b"fake audio")
        self.downloads.append(path)
        return path


class FakeTranscriber:
    def __init__(self, text: str = TRANSCRIPT, error: Exception | None = None) -> None:
        self.text = text
        self.error = error
        self.calls: list[Path] = []

    def transcribe(self, audio_path: Path) -> str:
        assert audio_path.exists()
        self.calls.append(audio_path)
        if self.error:
            raise self.error
        return self.text


def importer(
    fetcher: FakeFetcher,
    transcriber: FakeTranscriber | None = None,
    llm: LLMClient | None = None,
    **config: Any,
) -> tuple[VideoImporter, FakeTranscriber]:
    transcriber = transcriber or FakeTranscriber()
    return (
        VideoImporter(llm, VideoConfig(**config), fetcher=fetcher, transcriber=transcriber),
        transcriber,
    )


def ok_llm() -> tuple[LLMClient, list[dict[str, Any]]]:
    return make_llm(reply(json.dumps(DRAFT)))


# -- detection ------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("url", "platform"),
    [
        ("https://www.youtube.com/shorts/abcDEF12345", "youtube"),
        ("https://youtube.com/watch?v=abcDEF12345", "youtube"),
        ("https://m.youtube.com/watch?v=abcDEF12345", "youtube"),
        ("https://youtu.be/abcDEF12345", "youtube"),
        ("https://www.instagram.com/reel/C0dEreel/", "instagram"),
        ("https://www.instagram.com/reels/C0dEreel/", "instagram"),
        ("https://www.instagram.com/p/C0dEpost/", "instagram"),
        ("https://www.tiktok.com/@cook/video/7312345678901234567", "tiktok"),
        ("https://vm.tiktok.com/ZMabc123/", "tiktok"),
        ("https://www.facebook.com/watch/?v=123", "facebook"),
        ("https://www.facebook.com/cookpage/videos/123/", "facebook"),
        ("https://www.facebook.com/reel/123", "facebook"),
        ("https://fb.watch/abc123/", "facebook"),
        ("https://www.loveandlemons.com/hummus-recipe/", None),
        ("https://www.youtube.com/@priyacooks", None),
        ("https://www.instagram.com/priya.cooks/", None),
        ("https://notyoutube.com/watch?v=x", None),
        ("ftp://youtube.com/watch?v=x", None),
    ],
)
def test_detect_platform(url: str, platform: str | None) -> None:
    assert detect_platform(url) == platform


def test_caption_heuristic() -> None:
    assert caption_has_ingredients(info("ytdlp_youtube_short_caption.json")["description"])
    assert not caption_has_ingredients(
        info("ytdlp_instagram_reel_short_caption.json")["description"]
    )
    assert not caption_has_ingredients("2 days ago I made this\nso good\n#dal")
    assert caption_has_ingredients("2 cups rice\n1 tbsp ghee\npinch of salt")


# -- import paths ---------------------------------------------------------------------


def test_caption_only_skips_transcription() -> None:
    llm, bodies = ok_llm()
    fetcher = FakeFetcher(info("ytdlp_youtube_short_caption.json"))
    imp, transcriber = importer(fetcher, llm=llm)
    steps: list[str] = []

    result = imp.import_url(SHORT_URL, progress=steps.append)

    assert result.status == "ok"
    assert result.extraction_method == "video"
    recipe = result.recipe
    assert recipe.title == "Dal Tadka"
    assert str(recipe.source_url) == SHORT_URL
    assert recipe.source_platform == "youtube"
    assert recipe.source_author == "@priyacooks"
    assert str(recipe.image_url) == "https://i.ytimg.com/vi/abcDEF12345/hqdefault.jpg"
    assert transcriber.calls == [] and fetcher.downloads == []
    assert "downloading audio" not in steps
    prompt = bodies[0]["messages"][1]["content"]
    assert "1 katori toor dal" in prompt and "transcript" not in prompt.lower()


def test_caption_plus_transcript_and_temp_dir_removed() -> None:
    llm, bodies = ok_llm()
    fetcher = FakeFetcher(info("ytdlp_instagram_reel_short_caption.json"))
    imp, transcriber = importer(fetcher, llm=llm)

    result = imp.import_url(REEL_URL)

    assert result.status == "ok"
    assert result.extraction_method == "video"
    # ungrounded: transcript wording differs from the LLM's lines, still accepted
    assert result.recipe.source_platform == "instagram"
    assert result.recipe.source_author == "priya.cooks"
    assert len(transcriber.calls) == 1
    assert not fetcher.downloads[0].parent.exists()  # temp dir cleaned up
    prompt = bodies[0]["messages"][1]["content"]
    assert "recipe in the video" in prompt and TRANSCRIPT in prompt


def test_too_long_without_ingredient_caption_is_refused() -> None:
    llm, bodies = ok_llm()
    fetcher = FakeFetcher(info("ytdlp_instagram_reel_short_caption.json", duration=16 * 60))
    imp, transcriber = importer(fetcher, llm=llm, max_video_min=15)

    result = imp.import_url(REEL_URL)

    assert result.status == "needs_llm_fallback"
    assert "16 min" in result.reason and "15 min limit" in result.reason
    assert fetcher.downloads == [] and transcriber.calls == [] and bodies == []


def test_long_video_with_ingredient_caption_still_imports() -> None:
    llm, _ = ok_llm()
    fetcher = FakeFetcher(info("ytdlp_youtube_short_caption.json", duration=40 * 60))
    imp, transcriber = importer(fetcher, llm=llm)

    assert imp.import_url(SHORT_URL).status == "ok"
    assert transcriber.calls == []


def test_instagram_login_without_cookies_is_blocked() -> None:
    llm, bodies = ok_llm()
    imp, _ = importer(FakeFetcher(LoginRequiredError("login required")), llm=llm)

    result = imp.import_url(REEL_URL)

    assert result.status == "blocked"
    assert result.source_url == REEL_URL
    assert result.http_status is None
    assert "SOUSBRO_YTDLP_COOKIES" in result.reason and "cookies.txt" in result.reason
    assert bodies == []


def test_login_with_cookies_set_says_they_may_be_stale() -> None:
    llm, _ = ok_llm()
    imp, _ = importer(
        FakeFetcher(LoginRequiredError("login required")),
        llm=llm,
        cookies_file="/secret/cookies.txt",
    )
    result = imp.import_url(REEL_URL)
    assert result.status == "blocked"
    assert "expired" in result.reason
    assert "/secret/cookies.txt" not in result.reason  # never echo the path


def test_no_llm_needs_fallback_without_fetching() -> None:
    fetcher = FakeFetcher(AssertionError("must not fetch"))
    imp, _ = importer(fetcher, llm=None)

    result = imp.import_url(SHORT_URL)

    assert result.status == "needs_llm_fallback"
    assert "SOUSBRO_LLM_BASE_URL" in result.reason


@pytest.mark.parametrize(
    ("download_error", "transcribe_error"),
    [(FetchError("boom"), None), (None, RuntimeError("bad audio"))],
)
def test_audio_failure_falls_back_to_caption(
    download_error: Exception | None, transcribe_error: Exception | None
) -> None:
    llm, bodies = ok_llm()
    fetcher = FakeFetcher(info("ytdlp_instagram_reel_short_caption.json"), download_error)
    imp, _ = importer(fetcher, FakeTranscriber(error=transcribe_error), llm=llm)

    assert imp.import_url(REEL_URL).status == "ok"
    assert "transcript" not in bodies[0]["messages"][1]["content"].lower()


def test_no_caption_and_no_audio_needs_fallback() -> None:
    llm, bodies = ok_llm()
    meta = info("ytdlp_instagram_reel_short_caption.json", description=None)
    imp, _ = importer(FakeFetcher(meta, FetchError("boom")), llm=llm)

    result = imp.import_url(REEL_URL)

    assert result.status == "needs_llm_fallback"
    assert bodies == []


def test_video_config_from_env() -> None:
    assert VideoConfig.from_env({}) == VideoConfig()
    cfg = VideoConfig.from_env(
        {
            "SOUSBRO_WHISPER_MODEL": "base",
            "SOUSBRO_YTDLP_COOKIES": "/c.txt",
            "SOUSBRO_MAX_VIDEO_MIN": "5",
        }
    )
    assert cfg == VideoConfig("base", "/c.txt", 5.0)
    with pytest.raises(ValueError):
        VideoConfig.from_env({"SOUSBRO_MAX_VIDEO_MIN": "long"})


def test_heavy_libraries_are_not_imported() -> None:
    import sys

    import sousbro.api.main  # noqa: F401

    assert "faster_whisper" not in sys.modules
    assert "yt_dlp" not in sys.modules
