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
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the app at foreground priority while an in-app import runs, so Android (and HyperOS
 * in particular) doesn't cut its network when the user switches apps. The import itself runs in
 * Dart; this service only shows the ongoing "Importing recipe…" notification with a Cancel action.
 * Channel: lib/import/background_import.dart.
 */
class ImportForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_CANCEL -> {
                channel?.invokeMethod("cancel", null)
                stopNow()
            }
            else -> {
                val n = progress(this, intent?.getStringExtra(EXTRA_TEXT) ?: "")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(ONGOING_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                } else {
                    startForeground(ONGOING_ID, n)
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun stopNow() {
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelf()
    }

    companion object {
        private const val CHANNEL_ID = "imports"
        private const val ONGOING_ID = 41
        private const val RESULT_ID = 42
        private const val ACTION_CANCEL = "dev.sousbro.app.CANCEL_IMPORT"
        private const val EXTRA_TEXT = "text"
        private var channel: MethodChannel? = null

        fun register(engine: FlutterEngine, activity: Activity) {
            val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/background_import")
            channel = ch
            val ctx = activity.applicationContext
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        ensureChannel(ctx)
                        notifications(ctx).cancel(RESULT_ID)
                        val i = Intent(ctx, ImportForegroundService::class.java)
                            .putExtra(EXTRA_TEXT, call.argument<String>("text") ?: "")
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(i) else ctx.startService(i)
                            result.success(true)
                        } catch (e: Exception) {
                            // e.g. not allowed right now: the import still runs, only without the service.
                            result.success(false)
                        }
                    }
                    "update" -> {
                        notifications(ctx).notify(ONGOING_ID, progress(ctx, call.argument<String>("text") ?: ""))
                        result.success(null)
                    }
                    "finish" -> {
                        ctx.stopService(Intent(ctx, ImportForegroundService::class.java))
                        notifications(ctx).cancel(ONGOING_ID)
                        val title = call.argument<String>("title")
                        if (title != null) {
                            notifications(ctx).notify(RESULT_ID, finished(ctx, title, call.argument<String>("text") ?: ""))
                        }
                        result.success(null)
                    }
                    "clearResult" -> {
                        notifications(ctx).cancel(RESULT_ID)
                        result.success(null)
                    }
                    "requestPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                        }
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        val i = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}"))
                        activity.startActivity(i)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        private fun notifications(ctx: Context) = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        private fun ensureChannel(ctx: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            notifications(ctx).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Imports", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Progress of recipe imports"
                },
            )
        }

        @Suppress("DEPRECATION")
        private fun builder(ctx: Context): Notification.Builder =
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(ctx, CHANNEL_ID) else Notification.Builder(ctx))
                .setSmallIcon(R.drawable.ic_launcher_monochrome)
                .setContentIntent(openApp(ctx))

        /** Brings the app (singleTop) to the front: the review screen is already open there. */
        private fun openApp(ctx: Context): PendingIntent {
            val i = Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            return PendingIntent.getActivity(ctx, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        private fun progress(ctx: Context, text: String): Notification {
            val cancel = PendingIntent.getService(
                ctx,
                1,
                Intent(ctx, ImportForegroundService::class.java).setAction(ACTION_CANCEL),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            return builder(ctx)
                .setContentTitle("Importing recipe…")
                .setContentText(text)
                .setProgress(0, 0, true)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .addAction(Notification.Action.Builder(0, "Cancel", cancel).build())
                .build()
        }

        private fun finished(ctx: Context, title: String, text: String): Notification =
            builder(ctx).setContentTitle(title).setContentText(text).setAutoCancel(true).build()
    }
}
