package dev.sharelink.sharelink_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps the app running while files are transferred, also with the screen off. It does no work
 * itself: the core does, in the same process. Android requires the notification.
 */
class TransferService : Service() {
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var multicast: WifiManager.MulticastLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val text = intent?.getStringExtra(TEXT).orEmpty()
            startForeground(1, notification(text), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            hold()
        } catch (e: IllegalStateException) {
            // The app went to the background first, where Android does not allow this.
            stopSelf()
        }
        // Without the app there is nothing to continue.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        wake?.release()
        wifi?.release()
        multicast?.release()
        super.onDestroy()
    }

    private fun notification(text: String): Notification {
        val channel = NotificationChannel(CHANNEL, "Transfers", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        // The same intent as the launcher's, which returns to the open app. A plain one could start
        // a second copy of the screen, and with it a second core.
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val open = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("Transferring files")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    /** Called again for every change of the text, but takes each lock once. */
    private fun hold() {
        if (wake != null) return
        // Released when the service stops, which also happens if the app is closed.
        @Suppress("WakelockTimeout")
        wake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "sharelink:transfer")
            .apply { acquire() }
        val manager = applicationContext.getSystemService(WifiManager::class.java)
        // Up to Android 13, this keeps the Wi-Fi awake also with the screen off. From Android 14
        // on, the system replaces it with the low latency mode, which works only while the screen
        // is on and the app in front. The sender copes with a Wi-Fi that sleeps, see pace.rs.
        @Suppress("DEPRECATION")
        wifi = manager.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "sharelink:transfer")
            .apply { acquire() }
        // To find the other device again after a lost connection.
        multicast = manager.createMulticastLock("sharelink:transfer").apply { acquire() }
    }

    companion object {
        private const val CHANNEL = "transfers"
        private const val TEXT = "text"

        /** Starts the service, or changes its text. Null stops it. */
        fun show(context: Context, text: String?) {
            val intent = Intent(context, TransferService::class.java)
            if (text == null) {
                context.stopService(intent)
                return
            }
            try {
                // Not startForegroundService: stopping that one too early crashes the app, which a
                // small file would cause.
                context.startService(intent.putExtra(TEXT, text))
            } catch (e: IllegalStateException) {
                // In the background. The transfer still runs for as long as Android allows.
            }
        }
    }
}
