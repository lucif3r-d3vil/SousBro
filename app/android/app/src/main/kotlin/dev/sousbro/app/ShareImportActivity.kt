package dev.sousbro.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import java.util.UUID

/**
 * Share-to-import, fire and forget: finds the link in the shared text, hands it to
 * ImportForegroundService (the same queue the app uses), shows a short Toast and finishes at
 * once. No window of its own (Theme.NoDisplay), so nothing can float over the sharing app.
 * Progress and the result live in the notification.
 */
class ShareImportActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = if (intent?.action == Intent.ACTION_SEND) intent.getStringExtra(Intent.EXTRA_TEXT) else null
        val url = text?.let(::firstUrl)
        val message = when {
            url == null -> "No link found. Share a recipe link (a web page, Instagram reel or YouTube video)."
            !ImportForegroundService.enqueue(this, UUID.randomUUID().toString(), url, "share") ->
                "SousBro couldn't start the import. Open the app and paste the link."
            ImportForegroundService.canNotify(this) -> "Importing… you can keep scrolling"
            else -> "Importing… you can keep scrolling. Turn on SousBro's notifications to see when it's done."
        }
        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }

    companion object {
        private val urlRe = Regex("""https?://[^\s<>"]+""", RegexOption.IGNORE_CASE)
        private val trailing = Regex("""[.,;:!?)\]]+$""")

        /** First http(s) URL in shared text, like extractFirstUrl in lib/import/import_panel.dart. */
        fun firstUrl(text: String): String? = urlRe.find(text)?.value?.replace(trailing, "")
    }
}
