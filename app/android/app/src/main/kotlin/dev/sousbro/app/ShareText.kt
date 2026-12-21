package dev.sousbro.app

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Plain-text share sheet (the grocery list to WhatsApp and the like). No plugin needed. */
object ShareText {
    fun register(engine: FlutterEngine, activity: Activity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/share").setMethodCallHandler { call, result ->
            if (call.method != "text") return@setMethodCallHandler result.notImplemented()
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, call.argument<String>("text") ?: "")
                call.argument<String>("subject")?.let { putExtra(Intent.EXTRA_SUBJECT, it) }
            }
            // SousBro takes text/plain shares itself (import): keep it out of its own chooser.
            val chooser = Intent.createChooser(send, null).putExtra(
                Intent.EXTRA_EXCLUDE_COMPONENTS,
                arrayOf(ComponentName(activity, ShareImportActivity::class.java)),
            )
            activity.startActivity(chooser)
            result.success(null)
        }
    }
}
