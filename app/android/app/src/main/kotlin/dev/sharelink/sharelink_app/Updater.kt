package dev.sharelink.sharelink_app

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import java.io.File
import java.io.IOException

/**
 * Hands an update to Android, which asks the user and installs it. The core has downloaded the file
 * and compared its checksum before. See docs/SPEC.md, section 9.6.
 */
object Updater {
    /** Gets the reason when Android has not installed it. After a success, this app is closed. */
    var onNotInstalled: ((String) -> Unit)? = null

    /** The one that Android asks about. An answer to an older one means nothing. */
    private var session = -1

    /**
     * Android refuses other files itself, but only after its question, and without saying why. So
     * this looks first.
     */
    private fun check(context: Context, file: File, version: String) {
        val packages = context.packageManager
        val flags = PackageManager.GET_SIGNING_CERTIFICATES
        val own = packages.getPackageInfo(context.packageName, flags)
        val new = packages.getPackageArchiveInfo(file.path, flags)
        if (new == null || new.packageName != own.packageName || new.versionName != version) {
            throw IOException("the download is not Sharelink $version")
        }
        if (new.longVersionCode <= own.longVersionCode) {
            throw IOException("the download is not newer than this version")
        }
        val (newKeys, ownKeys) = keys(new) to keys(own)
        // Some systems cannot read them from a file. Android then still compares them itself.
        if (newKeys.isNotEmpty() && newKeys != ownKeys) {
            throw IOException(
                "it is signed with another key than this app. Android then needs this app removed " +
                    "first, which also removes the paired devices. Test builds always have another key",
            )
        }
    }

    private fun keys(info: PackageInfo): Set<String> =
        info.signingInfo?.apkContentsSigners.orEmpty().map { it.toCharsString() }.toSet()

    /** Returns once Android has the file. Its question comes a moment later. */
    fun install(context: Context, file: File, version: String) {
        check(context, file, version)
        val installer = context.packageManager.packageInstaller
        // One that the user has not answered. Android would keep its copy of the file.
        for (old in installer.mySessions) runCatching { installer.abandonSession(old.sessionId) }
        val wanted = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        wanted.setAppPackageName(context.packageName)
        wanted.setSize(file.length())
        // Never without the question, even where Android would allow it.
        if (Build.VERSION.SDK_INT >= 31) {
            wanted.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(wanted)
        session = id
        try {
            installer.openSession(id).use { open ->
                open.openWrite("sharelink.apk", 0, file.length()).use { to ->
                    file.inputStream().use { it.copyTo(to, 1 shl 20) }
                    open.fsync(to)
                }
                open.commit(answer(context, id))
            }
        } catch (e: Exception) {
            runCatching { installer.abandonSession(id) }
            throw e
        }
    }

    private fun answer(context: Context, id: Int) = PendingIntent.getBroadcast(
        context,
        id,
        Intent(context, UpdateAnswers::class.java),
        // Android adds its answer to the intent, which names this app's own receiver.
        PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0),
    ).intentSender

    fun answered(context: Context, intent: Intent) {
        if (intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != session) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        // For scripts/android-update.sh.
        Log.i("Sharelink", "Android's answer to the update: $status")
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val question = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            val shown = question != null && runCatching {
                context.startActivity(question.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }.isSuccess
            if (!shown) onNotInstalled?.invoke("Android could not show its question")
            return
        }
        val why = when (status) {
            PackageInstaller.STATUS_SUCCESS -> return
            PackageInstaller.STATUS_FAILURE_ABORTED -> "it was cancelled"
            PackageInstaller.STATUS_FAILURE_BLOCKED -> "this phone does not allow it"
            PackageInstaller.STATUS_FAILURE_STORAGE -> "there is not enough free space"
            PackageInstaller.STATUS_FAILURE_CONFLICT -> "it does not fit the installed version"
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "it does not fit this phone"
            else -> "Android refused it"
        }
        onNotInstalled?.invoke(why)
    }
}

/** Receives Android's answers. Not exported, so no other app can send one. */
class UpdateAnswers : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Updater.answered(context.applicationContext, intent)
    }
}
