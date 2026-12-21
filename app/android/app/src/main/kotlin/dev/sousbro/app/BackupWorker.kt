package dev.sousbro.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The automatic backup (WorkManager, daily or weekly, off by default). Starts a headless Flutter
 * engine at `backupWorkerMain`, which exports and writes into the chosen folder, then says "done".
 */
class BackupWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        val main = Handler(Looper.getMainLooper())
        val done = CountDownLatch(1)
        var ok = false
        var engine: FlutterEngine? = null
        main.post {
            try {
                val ctx = applicationContext
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(ctx)
                loader.ensureInitializationComplete(ctx, null)
                val e = FlutterEngine(ctx)
                engine = e
                FilesBridge.registerHeadless(e, ctx)
                AppInfo.register(e, ctx)
                MethodChannel(e.dartExecutor.binaryMessenger, "sousbro/backup_worker").setMethodCallHandler { call, result ->
                    if (call.method == "done") {
                        ok = call.arguments as? Boolean ?: false
                        result.success(null)
                        done.countDown()
                    } else {
                        result.notImplemented()
                    }
                }
                e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "backupWorkerMain"))
            } catch (_: Exception) {
                done.countDown()
            }
        }
        done.await(10, TimeUnit.MINUTES)
        main.post { engine?.destroy() }
        return if (ok) Result.success() else Result.failure()
    }
}
