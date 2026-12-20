"""Video importer: social/YouTube video URL -> Recipe via caption and (if needed) transcript.

Pipeline: detect platform -> LLM configured? -> yt-dlp metadata (no download) ->
caption already lists ingredients? -> LLM on caption only.
Otherwise: length cap -> download audio into a per-job temp dir -> faster-whisper
transcript -> LLM on caption + transcript. The temp dir is always deleted.

yt-dlp and faster-whisper sit behind small interfaces (VideoFetcher, Transcriber) so tests
never touch the network or load a model. Both libraries are imported lazily.
"""

from __future__ import annotations

import logging
import os
import re
import tempfile
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

from sousbro.importers.web import FetchError, validate_url
from sousbro.llm.client import LLMClient
from sousbro.llm.extract import extract_recipe
from sousbro.postprocess.ingredients import parse_ingredient
from sousbro.schema.recipe import Recipe
from sousbro.schema.result import Blocked, ImportOk, NeedsLLMFallback

log = logging.getLogger(__name__)

Progress = Callable[[str], None]

DEFAULT_WHISPER_MODEL = "small"
DEFAULT_MAX_VIDEO_MIN = 15.0
MAX_AUDIO_BYTES = 300 * 1024 * 1024
MAX_LLM_TEXT_CHARS = 20_000
MIN_CAPTION_INGREDIENT_LINES = 3

# host suffix -> platform; plus a path check per platform (None = any path)
_PLATFORMS: dict[str, tuple[tuple[str, ...], re.Pattern[str] | None]] = {
    "youtube": (
        ("youtube.com", "youtu.be", "youtube-nocookie.com"),
        re.compile(r"^/(watch|shorts/|live/|embed/|v/)"),
    ),
    "instagram": (("instagram.com",), re.compile(r"^/(?:[\w.]+/)?(reels?|p|tv)/[\w-]+")),
    "tiktok": (("tiktok.com",), re.compile(r"/video/\d+|^/t/")),
    "facebook": (
        ("facebook.com", "fb.watch"),
        re.compile(r"/videos?/|^/reels?/|^/watch|^/share/[rv]/"),
    ),
}
_SHORTLINK_HOSTS = frozenset({"youtu.be", "fb.watch", "vm.tiktok.com", "vt.tiktok.com"})

# Leading bullets, emoji and other symbols on caption lines ("🧄 2 cloves garlic")
_LEAD_SYMBOLS_RE = re.compile(r"^[^\w½¼¾⅓⅔⅛]+")


# Query params worth keeping on share links. Everything else (?igsh=, ?si=, ?avpt=, utm_*...)
# is tracking and is dropped, so the stored source_url is clean.
_KEEP_PARAMS: dict[str, frozenset[str]] = {
    "youtube": frozenset({"v", "t"}),
    "instagram": frozenset(),
    "tiktok": frozenset(),
}


def clean_share_url(url: str) -> str:
    """Strip tracking params and the fragment from Instagram/TikTok/YouTube links.
    Other URLs are returned unchanged."""
    platform = detect_platform(url)
    keep = _KEEP_PARAMS.get(platform) if platform else None
    if keep is None:
        return url
    parts = urlsplit(url.strip())
    params = [(k, v) for k, v in parse_qsl(parts.query, keep_blank_values=True) if k in keep]
    return urlunsplit((parts.scheme, parts.netloc, parts.path, urlencode(params), ""))


def detect_platform(url: str) -> str | None:
    """Platform name if `url` is a video URL we route to the video importer, else None."""
    try:
        parts = urlsplit(url.strip())
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return None
    host = parts.hostname.lower()
    for platform, (domains, path_re) in _PLATFORMS.items():
        if any(host == d or host.endswith("." + d) for d in domains):
            if host in _SHORTLINK_HOSTS:
                return platform
            if path_re is None or path_re.search(parts.path or "/"):
                return platform
            return None
    return None


def caption_has_ingredients(caption: str) -> bool:
    """3+ caption lines that start with a quantity or unit ("2 cups flour", "- 1 tsp salt")."""
    count = 0
    for line in caption.splitlines():
        line = _LEAD_SYMBOLS_RE.sub("", line).strip()
        if not line or len(line) > 120:
            continue
        ing = parse_ingredient(line)
        if ing.quantity is not None or ing.unit is not None:
            count += 1
            if count >= MIN_CAPTION_INGREDIENT_LINES:
                return True
    return False


# -- interfaces ------------------------------------------------------------------------


class RestrictedVideoError(Exception):
    """The platform won't show this video to the server. `kind` is one of: login, private,
    age, audience, rate_limit. Becomes a `blocked` result, not a failure."""

    def __init__(self, message: str, kind: str = "login") -> None:
        super().__init__(message)
        self.kind = kind


class VideoExtractError(Exception):
    """yt-dlp failed for a reason that is neither a restriction nor a network error."""


class VideoFetcher(Protocol):
    def extract_info(self, url: str) -> dict[str, Any]:
        """Metadata only (title, description, uploader, thumbnail, duration). No download.
        Raises RestrictedVideoError, FetchError (network) or VideoExtractError."""
        ...

    def download_audio(self, url: str, dest_dir: Path) -> Path:
        """Download the smallest usable audio into `dest_dir` and return the file path."""
        ...


class Transcriber(Protocol):
    def transcribe(self, audio_path: Path) -> str: ...


# -- yt-dlp ----------------------------------------------------------------------------

# yt-dlp error text -> restriction kind, checked in order against the lowercased message.
# "age" is matched as phrases only: a bare "age" would also hit "page" and "message".
_RESTRICTION_MARKERS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("private", ("private video", "video is private", "account is private")),
    (
        "age",
        ("age-restricted", "age restricted", "confirm your age", "inappropriate for some users"),
    ),
    (
        "audience",
        (
            "isn't available to everyone",
            "is not available to everyone",
            "can't be seen by certain audiences",
            "cannot be seen by certain audiences",
        ),
    ),
    (
        "login",
        (
            "login required",
            "behind the login",
            "log in",
            "sign in",
            "requested content is not available",
            "use --cookies",
            "cookies-from-browser",
        ),
    ),
    (
        "rate_limit",
        ("rate-limit reached", "rate limit reached", "too many requests", "http error 429"),
    ),
)
# Only these mean the network failed (502, "couldn't reach that site").
_NETWORK_MARKERS = (
    "timed out",
    "connection refused",
    "connection reset",
    "connection aborted",
    "remote end closed connection",
    "network is unreachable",
    "no route to host",
    "name or service not known",
    "temporary failure in name resolution",
    "nodename nor servname",
    "urlopen error",
    "http error 5",
)


def classify_ytdlp_error(message: str) -> Exception:
    """RestrictedVideoError (-> blocked), FetchError (network, 502) or VideoExtractError (500)."""
    lower = message.lower()
    for kind, markers in _RESTRICTION_MARKERS:
        if any(m in lower for m in markers):
            return RestrictedVideoError(message, kind)
    if any(m in lower for m in _NETWORK_MARKERS):
        return FetchError(f"video fetch failed: {message[:300]}")
    return VideoExtractError(f"video fetch failed: {message[:300]}")


class _QuietLogger:
    """Keep yt-dlp's output out of our logs (its messages can echo option values)."""

    def debug(self, msg: str) -> None:
        pass

    def info(self, msg: str) -> None:
        pass

    def warning(self, msg: str) -> None:
        pass

    def error(self, msg: str) -> None:
        pass


class YtDlpFetcher:
    def __init__(self, cookies_file: str | None = None, socket_timeout: float = 30.0) -> None:
        self._cookies_file = cookies_file
        self._socket_timeout = socket_timeout

    def _opts(self, **extra: Any) -> dict[str, Any]:
        opts: dict[str, Any] = {
            "quiet": True,
            "no_warnings": True,
            "noprogress": True,
            "noplaylist": True,
            "logger": _QuietLogger(),
            "socket_timeout": self._socket_timeout,
            **extra,
        }
        if self._cookies_file:
            opts["cookiefile"] = self._cookies_file
        return opts

    def _run(self, url: str, opts: dict[str, Any], *, download: bool) -> dict[str, Any]:
        import yt_dlp

        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                info = ydl.extract_info(url, download=download)
        except yt_dlp.utils.DownloadError as exc:
            msg = _strip_ansi(str(exc)).removeprefix("ERROR: ")
            raise classify_ytdlp_error(msg) from None
        if not isinstance(info, dict):
            raise FetchError("video fetch returned no metadata")
        return info

    def extract_info(self, url: str) -> dict[str, Any]:
        return self._run(url, self._opts(skip_download=True), download=False)

    def download_audio(self, url: str, dest_dir: Path) -> Path:
        # "bestaudio/best" always picks ONE file: an audio-only stream, or, when a site
        # only offers combined video+audio, that single combined file. There are no
        # postprocessors and no format merging, so yt-dlp never needs ffmpeg; the
        # transcriber decodes the audio track itself (faster-whisper uses PyAV).
        # "worstaudio" would be smaller, but some sites then serve near-unusable audio.
        opts = self._opts(
            format="bestaudio/best",
            outtmpl=str(dest_dir / "audio.%(ext)s"),
            postprocessors=[],
            max_filesize=MAX_AUDIO_BYTES,
            overwrites=True,
        )
        self._run(url, opts, download=True)
        files = [p for p in dest_dir.iterdir() if p.is_file() and not p.name.endswith(".part")]
        if not files:
            raise FetchError("video download produced no file (too large or unavailable)")
        return max(files, key=lambda p: p.stat().st_size)


def _strip_ansi(text: str) -> str:
    return re.sub(r"\x1b\[[0-9;]*m", "", text)


# -- faster-whisper --------------------------------------------------------------------


class FasterWhisperTranscriber:
    """CPU + int8. The model loads on first use, so the API process never imports it."""

    def __init__(self, model_size: str = DEFAULT_WHISPER_MODEL) -> None:
        self._model_size = model_size
        self._model: Any = None

    def transcribe(self, audio_path: Path) -> str:
        if self._model is None:
            from faster_whisper import WhisperModel

            self._model = WhisperModel(self._model_size, device="cpu", compute_type="int8")
        segments, _info = self._model.transcribe(str(audio_path), vad_filter=True)
        return " ".join(seg.text.strip() for seg in segments).strip()


# -- importer --------------------------------------------------------------------------


@dataclass(frozen=True)
class VideoConfig:
    whisper_model: str = DEFAULT_WHISPER_MODEL
    cookies_file: str | None = None
    max_video_min: float = DEFAULT_MAX_VIDEO_MIN

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> VideoConfig:
        env = os.environ if env is None else env
        raw_max = env.get("SOUSBRO_MAX_VIDEO_MIN", "").strip()
        try:
            max_min = float(raw_max) if raw_max else DEFAULT_MAX_VIDEO_MIN
        except ValueError:
            raise ValueError(f"SOUSBRO_MAX_VIDEO_MIN must be minutes, got {raw_max!r}") from None
        if max_min <= 0:
            raise ValueError("SOUSBRO_MAX_VIDEO_MIN must be > 0")
        return cls(
            whisper_model=env.get("SOUSBRO_WHISPER_MODEL", "").strip() or DEFAULT_WHISPER_MODEL,
            cookies_file=env.get("SOUSBRO_YTDLP_COOKIES", "").strip() or None,
            max_video_min=max_min,
        )


class VideoImporter:
    def __init__(
        self,
        llm: LLMClient | None,
        config: VideoConfig | None = None,
        *,
        fetcher: VideoFetcher | None = None,
        transcriber: Transcriber | None = None,
    ) -> None:
        self._config = config or VideoConfig()
        self._llm = llm
        self._fetcher = fetcher or YtDlpFetcher(cookies_file=self._config.cookies_file)
        self._transcriber = transcriber or FasterWhisperTranscriber(self._config.whisper_model)

    def import_url(
        self, url: str, progress: Progress | None = None
    ) -> ImportOk | NeedsLLMFallback | Blocked:
        url = clean_share_url(validate_url(url))
        report = progress or (lambda _msg: None)
        platform = detect_platform(url) or "video"

        if self._llm is None:
            return NeedsLLMFallback(
                source_url=url,
                reason="video import needs an LLM: set SOUSBRO_LLM_BASE_URL and "
                "SOUSBRO_LLM_MODEL, or paste the recipe text instead",
            )

        report("reading video info")
        try:
            info = self._fetcher.extract_info(url)
        except RestrictedVideoError as exc:
            return Blocked(
                source_url=url, http_status=None, reason=self._restricted_reason(platform, exc.kind)
            )

        webpage_url = _http(info.get("webpage_url"))
        source_url = clean_share_url(webpage_url) if webpage_url else url
        title = _str(info.get("title"))
        caption = _str(info.get("description")) or ""

        if caption_has_ingredients(caption):
            report("extracting recipe from caption")
            text = _llm_text(title, caption, transcript=None)
        else:
            duration = info.get("duration")
            limit = self._config.max_video_min
            if isinstance(duration, int | float) and duration > limit * 60:
                return NeedsLLMFallback(
                    source_url=source_url,
                    reason=f"video is {duration / 60:.0f} min, over the {limit:g} min limit "
                    "for transcription (SOUSBRO_MAX_VIDEO_MIN), and its caption has no "
                    "ingredient list; paste the recipe text instead",
                )
            transcript = self._transcript(url, platform, report)
            if isinstance(transcript, Blocked):
                return transcript
            if not transcript and not caption:
                return NeedsLLMFallback(
                    source_url=source_url,
                    reason="video has no caption and its audio could not be transcribed; "
                    "paste the recipe text instead",
                )
            report("extracting recipe from caption and transcript")
            text = _llm_text(title, caption, transcript=transcript)

        result = extract_recipe(
            self._llm, text, source_url, source_platform=platform, grounded=False
        )
        if isinstance(result, NeedsLLMFallback):
            return result
        recipe = Recipe.model_validate(
            {
                **result.model_dump(),
                "source_author": _author(info) or result.source_author,
                "source_platform": platform,
                "image_url": _http(info.get("thumbnail")) or result.image_url,
            }
        )
        return ImportOk(recipe=recipe, extraction_method="video")

    def _transcript(self, url: str, platform: str, report: Progress) -> str | Blocked | None:
        """Download audio to a per-job temp dir (always deleted) and transcribe it.
        None when that fails: the caller falls back to the caption alone."""
        with tempfile.TemporaryDirectory(prefix="sousbro-video-") as tmp:
            report("downloading audio")
            try:
                audio = self._fetcher.download_audio(url, Path(tmp))
            except RestrictedVideoError as exc:
                return Blocked(
                    source_url=url,
                    http_status=None,
                    reason=self._restricted_reason(platform, exc.kind),
                )
            except (FetchError, VideoExtractError) as exc:
                log.warning("audio download failed, using caption only: %s", exc)
                return None
            report("transcribing audio")
            try:
                return self._transcriber.transcribe(audio) or None
            except Exception:
                log.exception("transcription failed, using caption only")
                return None

    def _restricted_reason(self, platform: str, kind: str) -> str:
        name = _PLATFORM_NAMES.get(platform, platform)
        what = {
            "private": f"This {name} video is private",
            "age": f"This {name} video is age-restricted",
            "audience": f"This {name} video is restricted to certain audiences",
            "rate_limit": f"{name} is rate-limiting your server",
        }.get(kind, f"{name} requires a login for this video")
        if self._config.cookies_file:
            # never echo the cookies path
            return (
                f"{what}, even with SOUSBRO_YTDLP_COOKIES set; the cookies may have expired "
                "(export a fresh cookies.txt) or that account can't see it"
            )
        if platform == "instagram":
            return (
                f"{what}. Export cookies.txt from a logged-in browser and set "
                "SOUSBRO_YTDLP_COOKIES to its path, or paste the caption text instead"
            )
        return f"{what}; paste the recipe text instead"


_PLATFORM_NAMES = {
    "youtube": "YouTube",
    "instagram": "Instagram",
    "tiktok": "TikTok",
    "facebook": "Facebook",
}


def _llm_text(title: str | None, caption: str, transcript: str | None) -> str:
    parts = []
    if title:
        parts.append(f"Video title: {title}")
    if caption:
        parts.append(f"Video caption:\n{caption}")
    if transcript:
        parts.append(f"Spoken transcript (automatic, may contain errors):\n{transcript}")
    return "\n\n".join(parts)[:MAX_LLM_TEXT_CHARS]


def _str(value: Any) -> str | None:
    return value.strip() or None if isinstance(value, str) else None


def _http(value: Any) -> str | None:
    text = _str(value)
    return text if text and text.startswith(("http://", "https://")) else None


def _author(info: Mapping[str, Any]) -> str | None:
    """Creator handle when yt-dlp has one ("@handle"), else the display name."""
    uploader_id = _str(info.get("uploader_id"))
    if uploader_id and uploader_id.startswith("@"):
        return uploader_id
    return _str(info.get("channel")) or _str(info.get("uploader")) or uploader_id
