package dev.lanbeam.lan_beam

import android.app.Notification
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

class LanBeamNotificationListenerService : NotificationListenerService() {
    companion object {
        private const val MAX_BODY_LENGTH = 512

        @Volatile
        var onNotificationReceived: ((Map<String, Any>) -> Unit)? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (sbn.packageName == packageName) return
        val notification = sbn.notification ?: return
        if ((notification.flags and Notification.FLAG_ONGOING_EVENT) != 0) return
        if ((notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return

        val extras = notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val rawBody = (
            extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
                ?: extras.getCharSequence(Notification.EXTRA_TEXT)
            )?.toString()?.trim().orEmpty()
        if (title.isEmpty() && rawBody.isEmpty()) return

        val body = if (rawBody.length > MAX_BODY_LENGTH) {
            val end = if (Character.isHighSurrogate(rawBody[MAX_BODY_LENGTH - 1])) {
                MAX_BODY_LENGTH - 1
            } else {
                MAX_BODY_LENGTH
            }
            rawBody.substring(0, end)
        } else {
            rawBody
        }

        val appName = try {
            val pm = applicationContext.packageManager
            val appInfo = pm.getApplicationInfo(sbn.packageName, 0)
            pm.getApplicationLabel(appInfo).toString()
        } catch (_: Exception) {
            sbn.packageName
        }

        val payload = mapOf<String, Any>(
            "appName" to appName,
            "title" to title,
            "body" to body,
            "timestampMs" to sbn.postTime
        )

        val callback = onNotificationReceived ?: return
        mainHandler.post { callback(payload) }
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
