package dev.sousbro.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine

/**
 * Receives text shared from other apps and shows the import bottom sheet on a transparent
 * window over the sharing app. Runs the `shareMain` Dart entry point in its own engine.
 */
class ShareImportActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName(): String = "shareMain"

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        VideoBridge.register(flutterEngine, this)
    }
}
