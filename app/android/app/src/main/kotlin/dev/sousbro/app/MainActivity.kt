package dev.sousbro.app

import android.content.Context
import android.content.Intent
import android.content.res.Resources
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        applyWindowBackground()
        // A .sousbro file opened from another app becomes a deep link to its preview screen.
        if (savedInstanceState == null) OpenedFiles.takeOver(this, intent)?.let { intent = it }
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(OpenedFiles.takeOver(this, intent) ?: intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        VideoBridge.register(flutterEngine, this)
        ImportForegroundService.register(flutterEngine, this)
        CookTimers.register(flutterEngine, this)
        ShareText.register(flutterEngine, this)
        FilesBridge.register(flutterEngine, this)
        AppInfo.register(flutterEngine, this)
        UpdateBridge.register(flutterEngine, this)
        OpenedFiles.register(flutterEngine, this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sousbro/theme").setMethodCallHandler { call, result ->
            if (call.method == "apply") {
                val mode = call.argument<String>("mode") ?: "system"
                getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, mode).apply()
                applySplashTheme(mode)
                applyWindowBackground()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }

    /**
     * The system draws the splash before any app code runs. Android 13+ lets the app pick the
     * splash theme for the next launches; older versions follow the phone's dark mode (manifest).
     */
    private fun applySplashTheme(mode: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        splashScreen.setSplashScreenTheme(
            when (mode) {
                "light" -> R.style.SplashTheme_Light
                "dark" -> R.style.SplashTheme_Dark
                "amoled" -> R.style.SplashTheme_Amoled
                else -> Resources.ID_NULL // System: the manifest theme, light or dark with the phone
            },
        )
    }

    /** The window behind Flutter (seen until its first frame) matches the chosen theme. */
    private fun applyWindowBackground() {
        val color = when (getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "system")) {
            "light" -> CREAM
            "dark" -> CHARCOAL
            "amoled" -> BLACK
            else -> return
        }
        window.setBackgroundDrawable(ColorDrawable(color))
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ImportForegroundService.unregister(flutterEngine)
        CookTimers.unregister(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Activity result API needs a ComponentActivity; FlutterActivity still routes results here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (!FilesBridge.onActivityResult(requestCode, resultCode, data)) super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        isResumed = true
    }

    override fun onPause() {
        isResumed = false
        super.onPause()
    }

    companion object {
        /** The app is on screen: a pasted link's result is shown in the app, not as a notification. */
        @Volatile
        var isResumed = false

        private const val PREFS = "sousbro_theme"
        private const val KEY = "mode"
        private const val CREAM = 0xFFFFF8EE.toInt()
        private const val CHARCOAL = 0xFF1E1B18.toInt()
        private const val BLACK = 0xFF000000.toInt()
    }
}
