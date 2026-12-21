package dev.sousbro.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * `.sousbro` files opened from another app (WhatsApp, Files...): VIEW or SEND with a content://
 * URI. [MainActivity] swaps such an intent for `sousbro://open/open-file?token=<t>` before
 * Flutter sees it, so the router shows the preview screen. Dart then asks for the file, which is
 * copied (size-capped) into the cache and fully validated there. Nothing is imported until the
 * user taps Import; the file is never trusted.
 */
object OpenedFiles {
    private const val CHANNEL = "sousbro/opened"

    /** Same cap as a whole backup is allowed to be read at; a cookbook is far smaller. */
    const val MAX_BYTES = 512L * 1024 * 1024

    private val pending = ConcurrentHashMap<String, Uri>()
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** The deep link for a file intent, or null when [intent] isn't one. */
    fun takeOver(activity: Activity, intent: Intent?): Intent? {
        val uri = fileUri(intent) ?: return null
        val token = UUID.randomUUID().toString()
        pending[token] = uri
        return Intent(Intent.ACTION_VIEW, Uri.parse("sousbro://open/open-file?token=$token"), activity, MainActivity::class.java)
    }

    private fun fileUri(intent: Intent?): Uri? {
        val uri = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
            else -> null
        }
        return uri?.takeIf { it.scheme == "content" }
    }

    fun register(engine: FlutterEngine, activity: Activity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "copy") return@setMethodCallHandler result.notImplemented()
            // One use per token: a second preview of the same intent finds nothing.
            val uri = pending.remove(call.argument<String>("token") ?: "")
                ?: return@setMethodCallHandler result.error("gone", "This file is no longer available.", null)
            val dest = File(call.argument<String>("dest")!!)
            io.execute {
                try {
                    val name = displayName(activity, uri)
                    dest.parentFile?.mkdirs()
                    var total = 0L
                    activity.contentResolver.openInputStream(uri)!!.use { input ->
                        dest.outputStream().use { out ->
                            val buf = ByteArray(64 * 1024)
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                total += n
                                if (total > MAX_BYTES) throw TooLarge()
                                out.write(buf, 0, n)
                            }
                        }
                    }
                    main.post { result.success(mapOf("name" to name, "size" to total)) }
                } catch (e: TooLarge) {
                    dest.delete()
                    main.post { result.error("too_large", "This file is too large.", null) }
                } catch (e: Exception) {
                    dest.delete()
                    main.post { result.error("unreadable", "SousBro couldn't read this file.", null) }
                }
            }
        }
    }

    private fun displayName(activity: Activity, uri: Uri): String? = try {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    } catch (_: Exception) {
        null
    }

    private class TooLarge : Exception()
}
