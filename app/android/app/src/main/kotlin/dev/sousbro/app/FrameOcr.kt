package dev.sousbro.app

import android.graphics.Bitmap
import android.graphics.Color
import android.media.MediaMetadataRetriever
import android.os.Build
import com.googlecode.tesseract.android.TessBaseAPI
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.min

/**
 * The no-AI-video fallback: about one frame per second from a downloaded clip
 * (MediaMetadataRetriever, no ffmpeg), near-identical frames skipped, then on-device OCR with
 * Tesseract (tesseract4android). The language data is downloaded by Dart and checked here
 * against pinned SHA-256 sums before every use.
 */
object FrameOcr {
    /** Process ids whose OCR should stop (Cancel). */
    val cancelled: MutableSet<String> = ConcurrentHashMap.newKeySet()

    /** path -> (size, mtime) already verified in this process, so a big file isn't hashed every time. */
    private val verified = ConcurrentHashMap<String, Pair<Long, Long>>()

    class Cancelled : Exception("cancelled")

    fun durationSeconds(path: String): Double? {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(path)
            r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.let { it / 1000.0 }
        } catch (e: Exception) {
            null
        } finally {
            r.release()
        }
    }

    fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(1 shl 16)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    /** Throws if any language file is missing or doesn't match its pinned checksum. */
    private fun verify(dataPath: String, hashes: Map<String, String>) {
        for ((name, expected) in hashes) {
            val f = File(File(dataPath, "tessdata"), name)
            if (!f.isFile) throw IllegalStateException("OCR data missing: $name")
            val stamp = f.length() to f.lastModified()
            if (verified[f.path] == stamp) continue
            if (!sha256(f).equals(expected, ignoreCase = true)) {
                throw IllegalStateException("OCR data checksum mismatch: $name")
            }
            verified[f.path] = stamp
        }
    }

    /**
     * Reads text from frames of [path]. Returns frames looked at, frames kept after the
     * duplicate check, and the text of each kept frame.
     */
    fun read(
        path: String,
        processId: String,
        dataPath: String,
        languages: String,
        hashes: Map<String, String>,
        maxFrames: Int,
        fps: Double,
    ): Map<String, Any> {
        verify(dataPath, hashes)
        val retriever = MediaMetadataRetriever()
        val tess = TessBaseAPI()
        try {
            retriever.setDataSource(path)
            val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            if (!tess.init(dataPath, languages)) throw IllegalStateException("OCR engine could not start")
            val stepMs = (1000.0 / fps).toLong().coerceAtLeast(100)
            var t = 0L
            var frames = 0
            var last: IntArray? = null
            val texts = mutableListOf<String>()
            while (t <= durationMs && frames < maxFrames) {
                if (processId in cancelled) throw Cancelled()
                val frame = frameAt(retriever, t)
                frames++
                if (frame != null) {
                    val thumb = thumbnail(frame)
                    if (last == null || difference(thumb, last) > DUPLICATE_THRESHOLD) {
                        last = thumb
                        tess.setImage(frame)
                        val text = tess.utF8Text?.trim().orEmpty()
                        if (text.isNotEmpty()) texts.add(text)
                    }
                    frame.recycle()
                }
                t += stepMs
            }
            return mapOf("frames" to frames, "kept" to texts.size, "texts" to texts)
        } finally {
            tess.recycle()
            retriever.release()
            cancelled.remove(processId)
        }
    }

    private const val MAX_WIDTH = 1080
    private const val DUPLICATE_THRESHOLD = 3.0

    private fun frameAt(r: MediaMetadataRetriever, ms: Long): Bitmap? {
        val us = ms * 1000
        return if (Build.VERSION.SDK_INT >= 27) {
            val w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: MAX_WIDTH
            val h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: MAX_WIDTH
            val scale = min(1.0, MAX_WIDTH.toDouble() / w)
            r.getScaledFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST, (w * scale).toInt(), (h * scale).toInt())
        } else {
            r.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST)
        }
    }

    /** 32x32 grayscale, for spotting near-identical frames (new on-screen text still counts). */
    private fun thumbnail(b: Bitmap): IntArray {
        val small = Bitmap.createScaledBitmap(b, 32, 32, true)
        val px = IntArray(32 * 32)
        small.getPixels(px, 0, 32, 0, 0, 32, 32)
        if (small != b) small.recycle()
        return IntArray(px.size) { i ->
            val c = px[i]
            (Color.red(c) * 299 + Color.green(c) * 587 + Color.blue(c) * 114) / 1000
        }
    }

    /** Mean absolute difference in gray levels (0..255). */
    private fun difference(a: IntArray, b: IntArray): Double {
        var sum = 0L
        for (i in a.indices) sum += abs(a[i] - b[i])
        return sum.toDouble() / a.size
    }
}
