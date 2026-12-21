package dev.sousbro.app

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import org.json.JSONArray
import org.json.JSONObject
import java.util.GregorianCalendar
import java.util.TimeZone

/** One saved cook timer, as the Dart side writes it (`CookTimer.toJson`), reduced to what a reboot needs. */
data class SavedTimer(
    val id: String,
    val label: String,
    val recipeId: String,
    val recipeTitle: String,
    val step: Int,
    /** Null while paused. */
    val endsAtMillis: Long?,
)

/** What to do after a reboot: alarms to set again, timers that ran out while the phone was off, and the list to keep. */
data class BootPlan(val reschedule: List<SavedTimer>, val expired: List<SavedTimer>, val keep: List<SavedTimer>)

/** Pure logic behind [BootReceiver], kept free of Android types so JVM unit tests can run it. */
object BootReschedule {
    /** Running timers that still have time left are rescheduled; those whose end has passed are dropped. Paused timers stay as they are. */
    fun plan(timers: List<SavedTimer>, nowMillis: Long): BootPlan {
        val running = timers.filter { it.endsAtMillis != null }
        val (live, expired) = running.partition { it.endsAtMillis!! > nowMillis }
        return BootPlan(
            reschedule = live,
            expired = expired,
            keep = timers.filter { it.endsAtMillis == null || it.endsAtMillis > nowMillis },
        )
    }

    /** Title and text of the one notification for timers that ran out while the phone was off, or null when none did. */
    fun summary(expired: List<SavedTimer>): Pair<String, String>? {
        if (expired.isEmpty()) return null
        val title = if (expired.size == 1) "Timer finished while the phone was off" else "${expired.size} timers finished while the phone was off"
        return title to expired.joinToString(", ") { "${it.label} (${it.recipeTitle})" }
    }

    private val iso = Regex("""^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?Z$""")

    /** Parses Dart's UTC `toIso8601String()` (`2026-12-21T10:00:00.000Z`, maybe with microseconds). No java.time: minSdk is below 26. */
    fun parseUtcMillis(s: String): Long? {
        val m = iso.matchEntire(s) ?: return null
        val g = m.groupValues
        val cal = GregorianCalendar(TimeZone.getTimeZone("UTC")).apply {
            clear()
            set(g[1].toInt(), g[2].toInt() - 1, g[3].toInt(), g[4].toInt(), g[5].toInt(), g[6].toInt())
        }
        val millis = g[7].takeIf { it.isNotEmpty() }?.padEnd(3, '0')?.take(3)?.toInt() ?: 0
        return cal.timeInMillis + millis
    }
}

/**
 * Alarms don't survive a reboot. After BOOT_COMPLETED this sets the alarms of saved cook timers
 * again, drops the ones that ran out while the phone was off (one notification says so) and saves
 * the shorter list, so the app's timer bar agrees.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY, null) ?: return
        val objects = try {
            JSONArray(raw).let { a -> List(a.length()) { a.getJSONObject(it) } }
        } catch (_: Exception) {
            return
        }
        val timers = objects.mapNotNull { it.toSavedTimer() }
        val plan = BootReschedule.plan(timers, System.currentTimeMillis())
        for (t in plan.reschedule) {
            CookTimers.schedule(
                context, t.id, t.endsAtMillis!!, "Timer done: ${t.label}", "${t.recipeTitle} · step ${t.step + 1}", t.recipeId,
            )
        }
        if (plan.expired.isNotEmpty()) {
            val keepIds = plan.keep.map { it.id }.toSet()
            val kept = JSONArray().apply { objects.filter { it.optString("id") in keepIds }.forEach { put(it) } }
            prefs.edit().putString(KEY, kept.toString()).apply()
            BootReschedule.summary(plan.expired)?.let { (title, text) -> showExpired(context, title, text) }
        }
    }

    private fun JSONObject.toSavedTimer(): SavedTimer? = try {
        SavedTimer(
            id = getString("id"),
            label = getString("label"),
            recipeId = getString("recipe_id"),
            recipeTitle = getString("recipe_title"),
            step = getInt("step"),
            endsAtMillis = if (isNull("ends_at")) null else BootReschedule.parseUtcMillis(getString("ends_at")) ?: return null,
        )
    } catch (_: Exception) {
        null
    }

    private fun showExpired(ctx: Context, title: String, text: String) {
        val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName) ?: return
        val open = PendingIntent.getActivity(ctx, 0, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = CookTimers.notification(ctx, title, text, open)
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(BOOT_NOTIFICATION_ID, n)
    }

    companion object {
        /** shared_preferences (legacy API) stores Dart's keys here with a "flutter." prefix. */
        const val PREFS = "FlutterSharedPreferences"
        const val KEY = "flutter.cook_timers"
        const val BOOT_NOTIFICATION_ID = 4999
    }
}
