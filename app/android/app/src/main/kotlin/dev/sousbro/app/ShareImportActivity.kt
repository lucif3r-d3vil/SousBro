package dev.sousbro.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Receives text shared from other apps and shows the import bottom sheet over the sharing app,
 * on a non-floating window with a system-dimmed scrim (ShareSheetTheme). Runs the `shareMain` Dart entry point in its own engine.
 */
class ShareImportActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName(): String = "shareMain"

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        VideoBridge.register(flutterEngine, this)
        // "finish": Close, Done/Saved and Open end this activity cleanly (no lingering window).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sousbro/share").setMethodCallHandler { call, result ->
            if (call.method == "finish") {
                finish()
                @Suppress("DEPRECATION")
                overridePendingTransition(0, 0)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }
}
