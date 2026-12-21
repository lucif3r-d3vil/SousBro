package dev.sousbro.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.NotificationCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/** The installed version and the device's ABIs (for backups and the update check). */
object AppInfo {
    fun register(engine: FlutterEngine, context: Context) {
        val ctx = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/app").setMethodCallHandler { call, result ->
            if (call.method != "info") return@setMethodCallHandler result.notImplemented()
            val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
            result.success(mapOf("version" to (info.versionName ?: "0.0.0"), "abis" to Build.SUPPORTED_ABIS.toList()))
        }
    }
}

/** Pure checks, unit-tested in ApkSignatureTest. */
object ApkSignature {
    fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    /** The update must be signed by exactly the installed app's signers. Empty never matches. */
    fun matches(installed: Collection<String>, apk: Collection<String>): Boolean =
        installed.isNotEmpty() && installed.toSet() == apk.toSet()
}

/**
 * In-app updates: verifies a downloaded APK's signing certificate against the installed app's,
 * then hands it to PackageInstaller. Android always shows its own confirmation; nothing is ever
 * installed silently. The download and checksum happen in Dart (lib/update/).
 */
object UpdateBridge {
    private const val CHANNEL_ID = "updates"
    private const val NOTIFICATION_ID = 7301
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine, context: Context) {
        val ctx = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, "sousbro/update").setMethodCallHandler { call, result ->
            when (call.method) {
                "verifyApk" -> io.execute {
                    val reason = try {
                        verify(ctx, File(call.argument<String>("path")!!))
                    } catch (e: Exception) {
                        "The update couldn't be checked (${e.javaClass.simpleName})."
                    }
                    main.post { result.success(reason) }
                }
                "canInstall" -> result.success(Build.VERSION.SDK_INT < 26 || ctx.packageManager.canRequestPackageInstalls())
                "openInstallSettings" -> {
                    val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${ctx.packageName}"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    ctx.startActivity(intent)
                    result.success(null)
                }
                "install" -> io.execute {
                    try {
                        install(ctx, File(call.argument<String>("path")!!))
                        main.post { result.success(null) }
                    } catch (e: Exception) {
                        main.post { result.error("install", e.message ?: e.javaClass.simpleName, null) }
                    }
                }
                "progress" -> {
                    progress(ctx, call.argument<String>("title") ?: "Downloading update", call.argument<Int>("percent") ?: -1)
                    result.success(null)
                }
                "progressDone" -> {
                    nm(ctx).cancel(NOTIFICATION_ID)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Null when the APK is this app, signed by the installed app's certificate; else why not. */
    private fun verify(ctx: Context, apk: File): String? {
        val pm = ctx.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else @Suppress("DEPRECATION") PackageManager.GET_SIGNATURES
        val archive = pm.getPackageArchiveInfo(apk.path, flags) ?: return "The downloaded file isn't a valid app."
        if (archive.packageName != ctx.packageName) return "The downloaded app isn't SousBro."
        val installed = signers(pm.getPackageInfo(ctx.packageName, flags))
        val update = signers(archive)
        return if (ApkSignature.matches(installed, update)) null
        else "The update isn't signed with the same key as this app, so it was refused."
    }

    private fun signers(info: PackageInfo): List<String> {
        val sigs = if (Build.VERSION.SDK_INT >= 28 && info.signingInfo != null) {
            info.signingInfo!!.apkContentsSigners
        } else {
            @Suppress("DEPRECATION") info.signatures
        }
        return sigs?.map { ApkSignature.sha256Hex(it.toByteArray()) } ?: emptyList()
    }

    private fun install(ctx: Context, apk: File) {
        val installer = ctx.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(ctx.packageName)
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("sousbro.apk", 0, apk.length()).use { out ->
                apk.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val status = PendingIntent.getBroadcast(ctx, id, Intent(ctx, UpdateInstallReceiver::class.java), flags)
            session.commit(status.intentSender)
        }
    }

    private fun nm(ctx: Context) = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun progress(ctx: Context, title: String, percent: Int) {
        if (Build.VERSION.SDK_INT >= 26) {
            nm(ctx).createNotificationChannel(NotificationChannel(CHANNEL_ID, "App updates", NotificationManager.IMPORTANCE_LOW))
        }
        val n = NotificationCompat.Builder(ctx, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(title)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, percent.coerceIn(0, 100), percent < 0)
            .build()
        nm(ctx).notify(NOTIFICATION_ID, n)
    }
}

/** PackageInstaller's answer: show Android's confirmation screen, or say why it failed. */
class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_SUCCESS -> Unit
            else -> Toast.makeText(
                context,
                "Update not installed: ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "cancelled"}",
                Toast.LENGTH_LONG,
            ).show()
        }
    }
}
