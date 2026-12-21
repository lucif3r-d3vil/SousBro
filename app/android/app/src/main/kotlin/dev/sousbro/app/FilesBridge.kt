package dev.sousbro.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import androidx.core.content.FileProvider
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Backup files through the Storage Access Framework (no storage permission, no plugin): save a
 * file anywhere, open one, pick a folder for automatic backups (persisted tree permission) and
 * write/list/delete files in it, and share a file. Also schedules [BackupWorker].
 */
object FilesBridge {
    private const val CHANNEL = "sousbro/files"
    private const val REQ_SAVE = 7101
    private const val REQ_PICK = 7102
    private const val REQ_TREE = 7103
    private const val WORK = "auto_backup"

    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: ((Intent?) -> Unit)? = null
    private var pendingCode = 0

    /** The app's engine: every method, including the pickers. */
    fun register(engine: FlutterEngine, activity: Activity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveAs" -> launch(activity, REQ_SAVE, result, Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                }) { uri ->
                    copy(activity, result) { activity.contentResolver.openOutputStream(uri, "w")!!.use { out -> File(call.argument<String>("path")!!).inputStream().use { it.copyTo(out) } }; true }
                }
                "pick" -> launch(activity, REQ_PICK, result, Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*" // .sousbro has no registered MIME type
                }) { uri ->
                    copy(activity, result) {
                        val dest = File(call.argument<String>("dest")!!).apply { parentFile?.mkdirs() }
                        activity.contentResolver.openInputStream(uri)!!.use { input -> dest.outputStream().use { input.copyTo(it) } }
                        true
                    }
                }
                "pickFolder" -> launch(activity, REQ_TREE, result, Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)) { uri ->
                    activity.contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                    )
                    result.success(mapOf("uri" to uri.toString(), "name" to (folderName(activity, uri) ?: uri.lastPathSegment)))
                }
                "share" -> {
                    val file = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("name"))
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    activity.startActivity(Intent.createChooser(send, null))
                    result.success(null)
                }
                else -> handleCommon(activity, call, result)
            }
        }
    }

    /** A headless engine (the backup worker): folder access and scheduling, no pickers. */
    fun registerHeadless(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            handleCommon(context.applicationContext, call, result)
        }
    }

    private fun handleCommon(ctx: Context, call: MethodCall, result: MethodChannel.Result) {
        val tree = call.argument<String>("uri")?.let(Uri::parse)
        when (call.method) {
            "writeToFolder" -> copy(ctx, result) {
                val name = call.argument<String>("name")!!
                findChild(ctx, tree!!, name)?.let { DocumentsContract.deleteDocument(ctx.contentResolver, it) }
                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                val doc = DocumentsContract.createDocument(ctx.contentResolver, parent, "application/octet-stream", name)
                    ?: error("couldn't create $name")
                ctx.contentResolver.openOutputStream(doc, "w")!!.use { out ->
                    File(call.argument<String>("path")!!).inputStream().use { it.copyTo(out) }
                }
                null
            }
            "listFolder" -> copy(ctx, result) { children(ctx, tree!!).map { it.second } }
            "deleteFromFolder" -> copy(ctx, result) {
                findChild(ctx, tree!!, call.argument<String>("name")!!)?.let { DocumentsContract.deleteDocument(ctx.contentResolver, it) }
                null
            }
            "schedule" -> {
                val wm = WorkManager.getInstance(ctx)
                val days = call.argument<Int>("days")
                if (days == null) {
                    wm.cancelUniqueWork(WORK)
                } else {
                    val request = PeriodicWorkRequest.Builder(BackupWorker::class.java, days.toLong(), TimeUnit.DAYS)
                        .setConstraints(Constraints.Builder().setRequiresBatteryNotLow(true).setRequiresStorageNotLow(true).build())
                        .build()
                    wm.enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.UPDATE, request)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Called from MainActivity.onActivityResult. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != pendingCode || pending == null) return false
        val cb = pending!!
        pending = null
        cb(if (resultCode == Activity.RESULT_OK) data else null)
        return true
    }

    private fun launch(activity: Activity, code: Int, result: MethodChannel.Result, intent: Intent, onUri: (Uri) -> Unit) {
        pending?.invoke(null) // a picker left open: treat it as cancelled
        pendingCode = code
        pending = { data ->
            val uri = data?.data
            if (uri == null) {
                result.success(if (code == REQ_TREE) null else false)
            } else {
                try {
                    onUri(uri)
                } catch (e: Exception) {
                    result.error("files", e.message, null)
                }
            }
        }
        activity.startActivityForResult(intent, code)
    }

    /** Runs [work] off the main thread and answers on it. */
    private fun copy(ctx: Context, result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("files", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    private fun children(ctx: Context, tree: Uri): List<Pair<String, String>> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        val out = mutableListOf<Pair<String, String>>()
        ctx.contentResolver.query(uri, cols, null, null, null)?.use { c ->
            while (c.moveToNext()) out.add(c.getString(0) to (c.getString(1) ?: ""))
        } ?: error("can't read the backup folder")
        return out
    }

    private fun findChild(ctx: Context, tree: Uri, name: String): Uri? =
        children(ctx, tree).firstOrNull { it.second == name }?.let { DocumentsContract.buildDocumentUriUsingTree(tree, it.first) }

    private fun folderName(ctx: Context, tree: Uri): String? = try {
        val doc = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        ctx.contentResolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    } catch (_: Exception) {
        null
    }
}
