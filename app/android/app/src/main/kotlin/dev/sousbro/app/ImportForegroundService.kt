package dev.sousbro.app

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.Settings
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/**
 * Runs every import, from the share sheet and from the app, in a dataSync foreground service,
 * so switching apps or locking the screen doesn't stop it.
 *
 * The service owns a headless Flutter engine running the `importWorkerMain` Dart entry point
 * (lib/import/worker/): one ImportService and a first-in, first-out queue. This side only shows
 * the notifications, holds a partial wake lock while an import runs (15 min cap each) and relays
 * progress to the app's engine when it is open (channel "sousbro/background_import").
 */
class ImportForegroundService : Service() {
    private var worker: FlutterEngine? = null
    private var workerChannel: MethodChannel? = null
    private var workerReady = false
    private val pending = mutableListOf<Map<String, String>>()
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastStartId = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        // Must be in the foreground within seconds of startForegroundService, whatever the action.
        val n = ongoing(this, "Importing recipe…", "Starting…")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(ONGOING_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(ONGOING_ID, n)
        }
        when (intent?.action) {
            ACTION_ENQUEUE -> {
                val job = mapOf(
                    "id" to (intent.getStringExtra(EXTRA_ID) ?: return START_NOT_STICKY),
                    "url" to (intent.getStringExtra(EXTRA_URL) ?: return START_NOT_STICKY),
                    "source" to (intent.getStringExtra(EXTRA_SOURCE) ?: "share"),
                )
                enqueue(job)
            }
            ACTION_CANCEL -> {
                val id = intent.getStringExtra(EXTRA_ID)
                if (workerReady) {
                    workerChannel?.invokeMethod("cancel", mapOf("id" to id))
                } else {
                    pending.removeAll { id == null || it["id"] == id }
                    relay("cancelled", id, null)
                    stopIfIdle()
                }
            }
            ACTION_CANCEL_ALL -> {
                pending.clear()
                if (workerReady) {
                    workerChannel?.invokeMethod("cancelAll", null) // the worker then reports "idle"
                } else {
                    stopIfIdle()
                }
            }
            else -> stopIfIdle()
        }
        return START_NOT_STICKY
    }

    private fun enqueue(job: Map<String, String>) {
        if (workerReady) {
            workerChannel?.invokeMethod("enqueue", job)
        } else {
            pending.add(job)
            startWorker()
        }
    }

    private fun startWorker() {
        if (worker != null) return
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        val engine = FlutterEngine(applicationContext) // registers the app's plugins
        VideoBridge.register(engine, applicationContext)
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/import_worker")
        ch.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id")
            when (call.method) {
                "ready" -> {
                    workerReady = true
                    pending.forEach { ch.invokeMethod("enqueue", it) }
                    pending.clear()
                }
                "begin" -> {
                    acquireWakeLock()
                    show(call.argument<String>("title"), call.argument<String>("text"), id)
                    relay("progress", id, call.argument<String>("text"))
                }
                "progress" -> {
                    show(call.argument<String>("title"), call.argument<String>("text"), id)
                    relay("progress", id, call.argument<String>("text"))
                }
                "end" -> {
                    releaseWakeLock()
                    val outcome = call.argument<String>("outcome") ?: "failed"
                    val source = call.argument<String>("source")
                    val title = call.argument<String>("title")
                    // A pasted link with the app open: the app shows the result itself.
                    val appShowsIt = source == "paste" && MainActivity.isResumed && mainChannel != null
                    if (id != null && title != null && outcome != "cancelled" && !appShowsIt) {
                        // A shared recipe is already saved: offer "Save to…" (the cookbook picker).
                        val saved = outcome == "ok" && source == "share"
                        notifications(this).notify(resultId(id), result(this, id, title, call.argument<String>("text") ?: "", saved))
                    }
                    relay(outcome, id, null)
                }
                "dropped" -> relay("cancelled", id, null) // a waiting job was cancelled
                "idle" -> stopIfIdle()
            }
            result.success(null)
        }
        workerChannel = ch
        worker = engine
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "importWorkerMain"),
        )
    }

    private fun show(title: String?, text: String?, id: String?) {
        notifications(this).notify(ONGOING_ID, ongoing(this, title ?: "Importing recipe…", text ?: "", id))
    }

    /** Stops unless a newer start (another shared link) arrived meanwhile. */
    private fun stopIfIdle() {
        if (pending.isNotEmpty()) return
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelfResult(lastStartId)
    }

    private fun acquireWakeLock() {
        releaseWakeLock()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "sousbro:import").apply {
            setReferenceCounted(false)
            acquire(WAKE_LOCK_MS)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    override fun onDestroy() {
        releaseWakeLock()
        worker?.destroy()
        worker = null
        workerChannel = null
        workerReady = false
        if (instance === this) instance = null
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "imports"
        private const val ONGOING_ID = 41
        private const val WAKE_LOCK_MS = 15 * 60 * 1000L
        private const val ACTION_ENQUEUE = "dev.sousbro.app.ENQUEUE_IMPORT"
        private const val ACTION_CANCEL = "dev.sousbro.app.CANCEL_IMPORT"
        private const val ACTION_CANCEL_ALL = "dev.sousbro.app.CANCEL_ALL_IMPORTS"
        private const val EXTRA_ID = "id"
        private const val EXTRA_URL = "url"
        private const val EXTRA_SOURCE = "source"

        private var instance: ImportForegroundService? = null
        private var mainChannel: MethodChannel? = null

        /** Starts an import of [url] (queued behind any running one). Returns false if Android refused. */
        fun enqueue(ctx: Context, id: String, url: String, source: String): Boolean {
            ensureChannel(ctx)
            val i = Intent(ctx, ImportForegroundService::class.java)
                .setAction(ACTION_ENQUEUE)
                .putExtra(EXTRA_ID, id)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_SOURCE, source)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(i) else ctx.startService(i)
                true
            } catch (e: Exception) {
                false
            }
        }

        fun canNotify(ctx: Context): Boolean =
            Build.VERSION.SDK_INT < 33 ||
                ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

        /** Progress and results go to the app's engine while it is open. */
        private fun relay(type: String, id: String?, text: String?) {
            mainChannel?.invokeMethod("event", mapOf("type" to type, "id" to id, "text" to text))
        }

        fun register(engine: FlutterEngine, activity: Activity) {
            val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/background_import")
            mainChannel = ch
            val ctx = activity.applicationContext
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "enqueue" -> result.success(
                        enqueue(ctx, call.argument<String>("id")!!, call.argument<String>("url")!!, call.argument<String>("source") ?: "paste"),
                    )
                    "cancel" -> {
                        if (instance != null) {
                            ctx.startService(
                                Intent(ctx, ImportForegroundService::class.java)
                                    .setAction(ACTION_CANCEL)
                                    .putExtra(EXTRA_ID, call.argument<String>("id")),
                            )
                        }
                        result.success(null)
                    }
                    "cancelAll" -> {
                        if (instance != null) {
                            ctx.startService(Intent(ctx, ImportForegroundService::class.java).setAction(ACTION_CANCEL_ALL))
                        }
                        result.success(null)
                    }
                    "clearResult" -> {
                        call.argument<String>("id")?.let { notifications(ctx).cancel(resultId(it)) }
                        result.success(null)
                    }
                    "requestPermission" -> {
                        if (!canNotify(ctx)) activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}")))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        fun unregister(engine: FlutterEngine) {
            MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/background_import").setMethodCallHandler(null)
            mainChannel = null
        }

        private fun resultId(id: String) = 1000 + (id.hashCode() and 0xffff)

        private fun notifications(ctx: Context) = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        private fun ensureChannel(ctx: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            notifications(ctx).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Imports", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Progress and results of recipe imports"
                },
            )
        }

        @Suppress("DEPRECATION")
        private fun builder(ctx: Context): Notification.Builder =
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(ctx, CHANNEL_ID) else Notification.Builder(ctx))
                .setSmallIcon(R.drawable.ic_launcher_monochrome)

        private fun ongoing(ctx: Context, title: String, text: String, id: String? = null): Notification {
            ensureChannel(ctx)
            val cancel = PendingIntent.getService(
                ctx,
                1,
                Intent(ctx, ImportForegroundService::class.java).setAction(ACTION_CANCEL).putExtra(EXTRA_ID, id),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val open = PendingIntent.getActivity(
                ctx,
                0,
                Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            return builder(ctx)
                .setContentTitle(title)
                .setContentText(text)
                .setContentIntent(open)
                .setProgress(0, 0, true)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .addAction(Notification.Action.Builder(0, "Cancel", cancel).build())
                .build()
        }

        /**
         * "Recipe saved, tap to review" / "Recipe ready to review" / "Import failed": opens
         * /import/<id>. A [saved] recipe also gets "Save to…", which opens the cookbook picker.
         */
        private fun result(ctx: Context, id: String, title: String, text: String, saved: Boolean): Notification {
            fun link(path: String, code: Int) = PendingIntent.getActivity(
                ctx,
                code,
                Intent(Intent.ACTION_VIEW, Uri.parse("sousbro://open/$path"), ctx, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val b = builder(ctx).setContentTitle(title).setContentText(text)
                .setContentIntent(link("import/$id", resultId(id)))
                .setAutoCancel(true)
            if (saved) {
                @Suppress("DEPRECATION")
                b.addAction(Notification.Action.Builder(0, "Save to…", link("import/$id?saveTo=1", resultId(id) + 1)).build())
            }
            return b.build()
        }
    }
}
