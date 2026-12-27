package dev.sharelink.sharelink_app

import android.app.NotificationManager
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
        val note = shown
        if (note == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            val notification = Notifications.transfer(this, note)
            startForeground(Notifications.SERVICE, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            running = true
            hold()
        } catch (e: IllegalStateException) {
            // The app went to the background first, where Android does not allow this.
            stopSelf()
        }
        // Without the app there is nothing to continue.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        wake?.release()
        wifi?.release()
        multicast?.release()
        super.onDestroy()
    }

    /** Called again for every start, but takes each lock once. */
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
        /** What to show. Null if nothing is transferred. */
        private var shown: Map<String, Any?>? = null

        /** Whether the service has its notification, which can then simply be replaced. */
        private var running = false

        /** Starts the service, or changes what it shows. Null stops it. */
        fun show(context: Context, note: Map<String, Any?>?) {
            shown = note
            val intent = Intent(context, TransferService::class.java)
            if (note == null) {
                running = false
                context.stopService(intent)
                return
            }
            if (running) {
                context.getSystemService(NotificationManager::class.java)
                    .notify(Notifications.SERVICE, Notifications.transfer(context, note))
                return
            }
            try {
                // Not startForegroundService: stopping that one too early crashes the app, which a
                // small file would cause.
                context.startService(intent)
            } catch (e: IllegalStateException) {
                // In the background. The transfer still runs for as long as Android allows.
            }
        }
    }
}
