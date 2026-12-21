package dev.sousbro.app

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Cook timers: one alarm per timer that posts "Timer done" with an alarm sound, whether the
 * app is open, in the background or killed. Exact when "Alarms & reminders" is allowed
 * (SCHEDULE_EXACT_ALARM), else inexact. The Dart side keeps the timer list itself.
 */
object CookTimers {
    private const val CHANNEL_ID = "cook_timers"
    private const val ACTION_DONE = "dev.sousbro.app.COOK_TIMER_DONE"
    const val EXTRA_ID = "id"
    const val EXTRA_TITLE = "title"
    const val EXTRA_TEXT = "text"
    const val EXTRA_RECIPE = "recipeId"

    fun register(engine: FlutterEngine, activity: Activity) {
        val ctx = activity.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/cook_timers").setMethodCallHandler { call, result ->
            when (call.method) {
                "schedule" -> {
                    schedule(
                        ctx,
                        call.argument<String>("id")!!,
                        call.argument<Number>("at")!!.toLong(),
                        call.argument<String>("title") ?: "Timer done",
                        call.argument<String>("text") ?: "",
                        call.argument<String>("recipeId") ?: "",
                    )
                    result.success(null)
                }
                "cancel" -> {
                    cancel(ctx, call.argument<String>("id")!!)
                    result.success(null)
                }
                "canScheduleExact" -> result.success(canScheduleExact(ctx))
                "openExactAlarmSettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        activity.startActivity(
                            Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${ctx.packageName}")),
                        )
                    }
                    result.success(null)
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) {
                        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 8)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun unregister(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/cook_timers").setMethodCallHandler(null)
    }

    private fun alarms(ctx: Context) = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager

    private fun canScheduleExact(ctx: Context) =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarms(ctx).canScheduleExactAlarms()

    /** Same action and data for schedule and cancel, so cancel finds the same PendingIntent. */
    private fun intent(ctx: Context, id: String) =
        Intent(ctx, CookTimerReceiver::class.java).setAction(ACTION_DONE).setData(Uri.parse("sousbro-timer://$id"))

    private fun requestCode(id: String) = id.hashCode()

    fun notificationId(id: String) = 5000 + (id.hashCode() and 0xffff)

    fun schedule(ctx: Context, id: String, atMillis: Long, title: String, text: String, recipeId: String) {
        val pending = PendingIntent.getBroadcast(
            ctx,
            requestCode(id),
            intent(ctx, id).putExtra(EXTRA_ID, id).putExtra(EXTRA_TITLE, title).putExtra(EXTRA_TEXT, text)
                .putExtra(EXTRA_RECIPE, recipeId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val am = alarms(ctx)
        if (canScheduleExact(ctx)) {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, pending)
        } else {
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, pending)
        }
    }

    private fun cancel(ctx: Context, id: String) {
        PendingIntent.getBroadcast(
            ctx,
            requestCode(id),
            intent(ctx, id),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
        )?.let {
            alarms(ctx).cancel(it)
            it.cancel()
        }
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(notificationId(id))
    }

    private fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Cook timers", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Rings when a cooking timer is done"
                setSound(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                        ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build(),
                )
                enableVibration(true)
            },
        )
    }

    fun showDone(ctx: Context, id: String, title: String, text: String, recipeId: String) {
        val open = PendingIntent.getActivity(
            ctx,
            requestCode(id),
            Intent(Intent.ACTION_VIEW, Uri.parse("sousbro://open/recipe/$recipeId/cook"), ctx, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .notify(notificationId(id), notification(ctx, title, text, open))
    }

    /** An alarm-style notification on the cook timers channel. */
    @Suppress("DEPRECATION")
    fun notification(ctx: Context, title: String, text: String, open: PendingIntent): Notification {
        ensureChannel(ctx)
        val builder =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(ctx, CHANNEL_ID)
            } else {
                Notification.Builder(ctx)
                    .setPriority(Notification.PRIORITY_HIGH)
                    .setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM))
            }
        return builder
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_ALARM)
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
    }
}

/** A cook timer's alarm went off. */
class CookTimerReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra(CookTimers.EXTRA_ID) ?: return
        CookTimers.showDone(
            context,
            id,
            intent.getStringExtra(CookTimers.EXTRA_TITLE) ?: "Timer done",
            intent.getStringExtra(CookTimers.EXTRA_TEXT) ?: "",
            intent.getStringExtra(CookTimers.EXTRA_RECIPE) ?: "",
        )
    }
}
