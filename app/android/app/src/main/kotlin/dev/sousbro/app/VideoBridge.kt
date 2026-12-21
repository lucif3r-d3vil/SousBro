package dev.sousbro.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLException
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Platform channel for video import (lib/import/video/video_bridge.dart).
 *
 * Wraps youtubedl-android: yt-dlp metadata, single-file downloads chosen by Dart (a small
 * video-only stream, an audio-only stream or a muxed file; no merging, so no ffmpeg) and yt-dlp
 * self-updates. Every download goes into cacheDir/video/<processId>/, which Dart deletes with
 * `cleanup` after each import (and this side deletes on failure). yt-dlp errors are passed to
 * Dart as-is (code "ytdlp") so the classifier there decides blocked/network/failed.
 */
class VideoBridge private constructor(private val appContext: Context) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isReady" -> result.success(ready)
            "ensureReady" -> work(result) { ensureReady(); YoutubeDL.version(appContext) }
            "getInfo" -> work(result) { getInfo(call.arg("url"), call.arg("processId")) }
            "search" -> work(result) {
                search(call.arg("query"), call.argument<Number>("limit")!!.toInt(), call.arg("processId"))
            }
            "download" -> work(result) {
                download(
                    call.arg("url"),
                    call.arg("processId"),
                    call.arg("name"),
                    call.arg("format"),
                    call.arg("sort"),
                    call.argument<Number>("maxBytes")!!.toLong(),
                )
            }
            "cancel" -> {
                FrameOcr.cancelled.add(call.arg("processId"))
                result.success(YoutubeDL.destroyProcessById(call.arg("processId")))
            }
            "probeDuration" -> work(result) { FrameOcr.durationSeconds(call.arg("path")) }
            "sha256" -> work(result) { FrameOcr.sha256(File(call.arg("path"))) }
            "retain" -> work(result) { retain(call.arg("processId"), call.arg("importId")) }
            "findRetained" -> work(result) { findRetained(call.arg("importId"), call.arg("name")) }
            "purgeRetained" -> work(result) { purgeRetained(call.argument<Number>("maxAgeMs")!!.toLong()) }
            "discardRetained" -> work(result) { File(retainedDir(), safeId(call.arg("importId"))).deleteRecursively() }
            "ocrFrames" -> work(result) {
                FrameOcr.read(
                    call.arg("path"),
                    call.arg("processId"),
                    call.arg("dataPath"),
                    call.arg("languages"),
                    call.argument<Map<String, String>>("hashes")!!,
                    call.argument<Number>("maxFrames")!!.toInt(),
                    call.argument<Number>("fps")!!.toDouble(),
                )
            }
            "cleanup" -> work(result) {
                FrameOcr.cancelled.remove(call.arg("processId"))
                File(videoCacheDir(), safeId(call.arg("processId"))).deleteRecursively()
            }
            "version" -> work(result) { ensureReady(); YoutubeDL.version(appContext) }
            "update" -> work(result) {
                ensureReady()
                val channel = when (call.argument<String>("channel")) {
                    "nightly" -> YoutubeDL.UpdateChannel.NIGHTLY
                    else -> YoutubeDL.UpdateChannel.STABLE
                }
                val status = YoutubeDL.updateYoutubeDL(appContext, channel)
                mapOf(
                    "updated" to (status == YoutubeDL.UpdateStatus.DONE),
                    "version" to YoutubeDL.version(appContext),
                )
            }
            else -> result.notImplemented()
        }
    }

    /** First call unpacks the bundled Python (a few seconds). Clears leftover downloads too. */
    private fun ensureReady() {
        synchronized(lock) {
            if (ready) return
            YoutubeDL.getInstance().init(appContext)
            videoCacheDir().deleteRecursively()
            ready = true
        }
    }

    /** Metadata only, as yt-dlp's raw JSON (title, description, uploader_id, thumbnail, duration...). */
    private fun getInfo(url: String, processId: String): String {
        ensureReady()
        val request = baseRequest(url)
            .addOption("--dump-single-json")
            .addOption("--skip-download")
        return YoutubeDL.getInstance().execute(request, processId, null).out
    }

    /**
     * Discover: yt-dlp's YouTube search ("ytsearchN:<query>"), flat, so one results page and no
     * per-video requests. Metadata only (id, title, channel, duration, description snippet), never
     * a download. Returns yt-dlp's raw JSON playlist.
     */
    private fun search(query: String, limit: Int, processId: String): String {
        ensureReady()
        val clean = query.replace(Regex("[\\r\\n]"), " ").trim().take(120)
        require(clean.isNotEmpty()) { "empty search" }
        val request = YoutubeDLRequest("ytsearch${limit.coerceIn(1, 20)}:$clean")
            .addOption("--flat-playlist")
            .addOption("--dump-single-json")
            .addOption("--skip-download")
            .addOption("--no-warnings")
            .addOption("--socket-timeout", 20)
        return YoutubeDL.getInstance().execute(request, processId, null).out
    }

    /**
     * One file picked by yt-dlp's [format] selector and [sort] order, saved as `<name>.<ext>` in this
     * import's folder (several downloads of one import share it). No merging and no post-processing,
     * so no ffmpeg. Returns the file's absolute path.
     */
    private fun download(url: String, processId: String, name: String, format: String, sort: String, maxBytes: Long): String {
        ensureReady()
        val dir = File(videoCacheDir(), safeId(processId))
        val base = safeId(name)
        dir.mkdirs()
        fun mine() = dir.listFiles()?.filter { it.isFile && it.name.startsWith("$base.") }.orEmpty()
        mine().forEach { it.delete() }
        try {
            val request = baseRequest(url)
                .addOption("-f", format)
                .addOption("-S", sort)
                .addOption("--max-filesize", maxBytes)
                .addOption("--no-part")
                .addOption("--force-overwrites")
                .addOption("-o", File(dir, "$base.%(ext)s").absolutePath)
            YoutubeDL.getInstance().execute(request, processId, null)
            return mine().filter { it.length() > 0 }.maxByOrNull { it.length() }?.absolutePath
                ?: throw YoutubeDLException("download produced no file (over the size limit or unavailable)")
        } catch (e: Throwable) {
            mine().forEach { it.delete() }
            throw e
        }
    }

    private fun baseRequest(url: String) = YoutubeDLRequest(url)
        .addOption("--no-playlist")
        .addOption("--no-warnings")
        .addOption("--socket-timeout", 30)

    private fun videoCacheDir() = File(appContext.cacheDir, "video")

    /** Clips of failed imports, kept for an hour so Retry doesn't download again. */
    private fun retainedDir() = File(appContext.cacheDir, "retained")

    /** Moves this import's downloads to retained/<importId> (replacing older ones). */
    private fun retain(processId: String, importId: String): Boolean {
        val from = File(videoCacheDir(), safeId(processId))
        if (!from.isDirectory || from.listFiles().isNullOrEmpty()) return false
        val to = File(retainedDir(), safeId(importId))
        to.deleteRecursively()
        to.parentFile?.mkdirs()
        if (!from.renameTo(to)) {
            from.copyRecursively(to, overwrite = true)
            from.deleteRecursively()
        }
        to.setLastModified(System.currentTimeMillis())
        return true
    }

    /** A kept `<name>.<ext>` of an earlier try of [importId], or null. */
    private fun findRetained(importId: String, name: String): String? {
        val dir = File(retainedDir(), safeId(importId))
        val base = safeId(name)
        return dir.listFiles()?.filter { it.isFile && it.length() > 0 && it.name.startsWith("$base.") }
            ?.maxByOrNull { it.length() }?.absolutePath
    }

    /** Deletes kept clips older than [maxAgeMs]. Returns how many folders went. */
    private fun purgeRetained(maxAgeMs: Long): Int {
        val cutoff = System.currentTimeMillis() - maxAgeMs
        var n = 0
        retainedDir().listFiles()?.forEach {
            if (it.lastModified() < cutoff) {
                it.deleteRecursively()
                n++
            }
        }
        return n
    }

    /** Process ids come from Dart; keep them usable as a single path segment. */
    private fun safeId(id: String) = id.replace(Regex("[^A-Za-z0-9_-]"), "_")

    private fun <T> work(result: MethodChannel.Result, block: () -> T) {
        executor.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (e: YoutubeDL.CanceledException) {
                main.post { result.error("cancelled", "cancelled", null) }
            } catch (e: FrameOcr.Cancelled) {
                main.post { result.error("cancelled", "cancelled", null) }
            } catch (e: YoutubeDLException) {
                main.post { result.error("ytdlp", e.message ?: e.toString(), null) }
            } catch (e: Throwable) {
                main.post { result.error("error", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun MethodCall.arg(name: String): String = argument<String>(name)!!

    companion object {
        const val CHANNEL = "dev.sousbro.app/video"
        private val executor = Executors.newCachedThreadPool()
        private val lock = Any()
        @Volatile private var ready = false

        /** Call from configureFlutterEngine in every activity that runs imports. */
        fun register(engine: FlutterEngine, context: Context) {
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                .setMethodCallHandler(VideoBridge(context.applicationContext))
        }
    }
}
