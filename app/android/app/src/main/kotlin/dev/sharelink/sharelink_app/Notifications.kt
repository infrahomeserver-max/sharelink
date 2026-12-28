package dev.sharelink.sharelink_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log
import java.util.UUID

/**
 * Shows transfers and offers of files, with buttons. It decides nothing: the app says what to show,
 * and gets told which button was pressed. All of it runs on the main thread.
 */
object Notifications {
    /** The notification that keeps the app running, see TransferService. */
    const val SERVICE = 1
    private const val TRANSFERS = "transfers"
    private const val OFFERS = "offers"

    /** More would fill the screen. All of them are in the app. */
    private const val MOST = 5

    /** Names come from other devices, and Android refuses very long texts. */
    private const val LONGEST = 300

    /**
     * Different each time the app starts. The numbers start again at 1 then, so a button that is
     * left over from before could otherwise accept something else.
     */
    private val run = UUID.randomUUID().toString()

    /** Gets the button and the number of the transfer or offer. */
    var onPressed: ((String, Int) -> Unit)? = null

    /** Whether the app is on the screen, where it shows offers itself. */
    var appIsVisible = false

    private var transfers = emptySet<Int>()
    private var offers = emptySet<Int>()

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    /** The first one keeps the app running. Without any, that ends. */
    fun showTransfers(context: Context, notes: List<Map<String, Any?>>) {
        TransferService.show(context, notes.firstOrNull())
        val others = notes.drop(1).take(MOST)
        for (note in others) {
            manager(context).notify(TRANSFERS, note["number"] as Int, transfer(context, note))
        }
        val now = others.map { it["number"] as Int }.toSet()
        for (gone in transfers - now) manager(context).cancel(TRANSFERS, gone)
        transfers = now
    }

    fun showOffers(context: Context, notes: List<Map<String, Any?>>) {
        val now = notes.take(MOST)
        for (note in now) {
            val number = note["number"] as Int
            if (number !in offers) manager(context).notify(OFFERS, number, offer(context, note))
        }
        val numbers = now.map { it["number"] as Int }.toSet()
        for (gone in offers - numbers) manager(context).cancel(OFFERS, gone)
        offers = numbers
    }

    /** After the user has allowed notifications. What was shown before was not visible. */
    fun showAgain() {
        offers = emptySet()
    }

    /** Also those from before a crash, whose buttons no longer work. */
    fun clear(context: Context) {
        manager(context).cancelAll()
        transfers = emptySet()
        offers = emptySet()
    }

    fun transfer(context: Context, note: Map<String, Any?>): Notification {
        val number = note["number"] as Int
        val percent = note["percent"] as Int?
        // Without a sound, since the user knows of it.
        val builder = builder(context, TRANSFERS, "Transfers", NotificationManager.IMPORTANCE_LOW, note)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setProgress(100, percent ?: 0, percent == null)
        if (percent != null) builder.setSubText("$percent%")
        // Android would otherwise wait for 10 seconds.
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        if (note["canPause"] == true) builder.addAction(button(context, "Pause", "pause", number).build())
        if (note["canCancel"] == true) builder.addAction(button(context, "Cancel", "cancel", number).build())
        return builder.build()
    }

    private fun offer(context: Context, note: Map<String, Any?>): Notification {
        val number = note["number"] as Int
        val accept = button(context, "Accept", "accept", number)
        // Someone who finds the phone locked must not accept files.
        if (Build.VERSION.SDK_INT >= 31) accept.setAuthenticationRequired(true)
        val builder = builder(context, OFFERS, "Files offered to you", NotificationManager.IMPORTANCE_HIGH, note)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setStyle(Notification.BigTextStyle().bigText(short(note["text"])))
            .addAction(button(context, "Decline", "decline", number).build())
            .addAction(accept.build())
        if (appIsVisible) {
            // Only in the shade: it would cover the same question in the app.
            builder.setGroup(OFFERS).setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        }
        return builder.build()
    }

    private fun short(text: Any?) = (text as String).take(LONGEST)

    private fun builder(
        context: Context,
        channel: String,
        name: String,
        importance: Int,
        note: Map<String, Any?>,
    ): Notification.Builder {
        manager(context).createNotificationChannel(NotificationChannel(channel, name, importance))
        // The same intent as the launcher's, which returns to the open app. A plain one could start
        // a second copy of the screen, and with it a second core.
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: Intent(context, MainActivity::class.java)
        return Notification.Builder(context, channel)
            .setContentTitle(short(note["title"]))
            .setContentText(short(note["text"]))
            .setContentIntent(PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_IMMUTABLE))
            .setOnlyAlertOnce(true)
    }

    private fun button(context: Context, title: String, button: String, number: Int): Notification.Action.Builder {
        // Android tells two of them apart by the action, not by the extras.
        val intent = Intent(context, NotificationButtons::class.java)
            .setAction("$run $button $number")
            .putExtra(RUN, run)
            .putExtra(BUTTON, button)
            .putExtra(NUMBER, number)
        val pressed = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        return Notification.Action.Builder(null as Icon?, title, pressed)
    }

    fun pressed(context: Context, intent: Intent) {
        val listener = onPressed
        if (intent.getStringExtra(RUN) != run || listener == null) {
            // The app was closed, and with it what this belonged to.
            clear(context)
            return
        }
        listener(intent.getStringExtra(BUTTON).orEmpty(), intent.getIntExtra(NUMBER, 0))
    }

    private const val RUN = "run"
    const val BUTTON = "button"
    private const val NUMBER = "number"
}

/** Receives the buttons. Not exported, so only this app's own notifications can call it. */
class NotificationButtons : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // For scripts/android-smoke.sh: tells a tap that got lost from one that did not work.
        Log.i("Sharelink", "Notification button: ${intent.getStringExtra(Notifications.BUTTON)}")
        Notifications.pressed(context.applicationContext, intent)
    }
}
