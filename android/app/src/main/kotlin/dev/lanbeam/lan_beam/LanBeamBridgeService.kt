package dev.lanbeam.lan_beam

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Persistent foreground service keeping LanBeam's pinned TLS WSS pool,
 * Private Listening AudioTrack, call auto-pause, OTP mirroring, and
 * Find My Phone alive when the screen locks or app is backgrounded.
 *
 * Also hosts a framework [MediaSession] with lock-screen `MediaStyle` controls
 * and an optional [VolumeProvider] mapping the hardware volume rocker to PC volume.
 */
class LanBeamBridgeService : Service() {
    companion object {
        private const val CHANNEL_ID = "lanbeam_bridge_channel"
        private const val NOTIFICATION_ID = 45821
        private const val VOLUME_STEP = 5

        const val ACTION_START_OR_UPDATE = "dev.lanbeam.lan_beam.action.START_OR_UPDATE"
        const val ACTION_STOP_SERVICE = "dev.lanbeam.lan_beam.action.STOP_SERVICE"
        const val ACTION_MEDIA_PLAY_PAUSE = "dev.lanbeam.lan_beam.action.MEDIA_PLAY_PAUSE"
        const val ACTION_MEDIA_SEEK_BACK = "dev.lanbeam.lan_beam.action.MEDIA_SEEK_BACK"
        const val ACTION_MEDIA_SEEK_FORWARD = "dev.lanbeam.lan_beam.action.MEDIA_SEEK_FORWARD"
        const val ACTION_MEDIA_MUTE_TOGGLE = "dev.lanbeam.lan_beam.action.MEDIA_MUTE_TOGGLE"
        const val ACTION_STOP_PRIVATE_LISTEN = "dev.lanbeam.lan_beam.action.STOP_PRIVATE_LISTEN"
        const val ACTION_WAKE_SCREEN = "dev.lanbeam.lan_beam.action.WAKE_SCREEN"
    }

    private var mediaSession: MediaSession? = null
    private var volumeProvider: VolumeProvider? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var stopDispatched: Boolean = false

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        initMediaSession()
        acquireLocks()
        LanBeamBridgeRuntime.isServiceRunning = true
        LanBeamBridgeRuntime.ensureContinuityHooks(this)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null && LanBeamBridgeRuntime.bridgeEventSink == null) {
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }

        when (intent?.action) {
            ACTION_STOP_SERVICE -> {
                stopDispatched = true
                LanBeamBridgeRuntime.stopAudioPlayback()
                LanBeamBridgeRuntime.isPrivateListening = false
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "stop_service"))
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_MEDIA_PLAY_PAUSE -> {
                LanBeamBridgeRuntime.vibrateLightClick(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_play_pause"))
            }
            ACTION_MEDIA_SEEK_BACK -> {
                LanBeamBridgeRuntime.vibrateLightClick(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_back"))
            }
            ACTION_MEDIA_SEEK_FORWARD -> {
                LanBeamBridgeRuntime.vibrateLightClick(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_forward"))
            }
            ACTION_MEDIA_MUTE_TOGGLE -> {
                LanBeamBridgeRuntime.vibrateLightClick(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_mute_toggle"))
            }
            ACTION_STOP_PRIVATE_LISTEN -> {
                LanBeamBridgeRuntime.vibrateLightClick(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(
                    mapOf("action" to "stop_private_listening")
                )
            }
            ACTION_WAKE_SCREEN -> {
                LanBeamBridgeRuntime.vibrateWakePulse(this)
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "wake_screen"))
            }
        }

        updateMediaSession()
        val notification = buildNotification()
        startForegroundCompat(notification)
        LanBeamBridgeRuntime.requestTileUpdates(this)
        return START_NOT_STICKY
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "LanBeam Background Bridge",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Keeps PC connection, Private Listening, and lock-screen controls active."
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun initMediaSession() {
        val session = MediaSession(this, "LanBeamRemote")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_play_pause"))
            }

            override fun onPause() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_play_pause"))
            }

            override fun onRewind() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_back"))
            }

            override fun onSkipToPrevious() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_back"))
            }

            override fun onFastForward() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_forward"))
            }

            override fun onSkipToNext() {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_seek_forward"))
            }

            override fun onStop() {
                val action = if (LanBeamBridgeRuntime.isPrivateListening) {
                    "stop_private_listening"
                } else {
                    "media_mute_toggle"
                }
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to action))
            }
        })
        session.isActive = true
        mediaSession = session
    }

    private fun updateMediaSession() {
        val session = mediaSession ?: return
        val shouldActivate =
            LanBeamBridgeRuntime.lockScreenMediaEnabled ||
                (LanBeamBridgeRuntime.volumeRockerControlsPc && LanBeamBridgeRuntime.isPcOnline)
        if (!shouldActivate) {
            if (volumeProvider != null) {
                volumeProvider = null
                session.setPlaybackToLocal(
                    android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
            }
            session.setPlaybackState(
                PlaybackState.Builder()
                    .setActions(0L)
                    .setState(PlaybackState.STATE_NONE, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 0f)
                    .build()
            )
            if (session.isActive) {
                session.isActive = false
            }
            return
        }
        if (!session.isActive) {
            session.isActive = true
        }

        val title = LanBeamBridgeRuntime.activePcName.ifBlank { "LanBeam Bridge" }
        val subtitle = if (LanBeamBridgeRuntime.isPcOnline) {
            val base = "${LanBeamBridgeRuntime.playerName} · ${LanBeamBridgeRuntime.playerTitle}"
            if (LanBeamBridgeRuntime.isPrivateListening) "$base · Listening" else base
        } else {
            "Waiting for PC on LAN"
        }

        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, subtitle)
            .build()
        session.setMetadata(metadata)

        val pbState = if (LanBeamBridgeRuntime.isPcOnline) {
            PlaybackState.STATE_PLAYING
        } else {
            PlaybackState.STATE_PAUSED
        }
        val state = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_REWIND or
                    PlaybackState.ACTION_FAST_FORWARD or
                    PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                    PlaybackState.ACTION_SKIP_TO_NEXT or
                    PlaybackState.ACTION_STOP
            )
            .setState(pbState, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 1.0f)
            .build()
        session.setPlaybackState(state)

        val useRemoteVolume =
            LanBeamBridgeRuntime.volumeRockerControlsPc && LanBeamBridgeRuntime.isPcOnline
        val targetVol = LanBeamBridgeRuntime.pcVolumePercent.coerceIn(0, 100)
        if (useRemoteVolume) {
            val existing = volumeProvider
            if (existing != null) {
                existing.currentVolume = targetVol
            } else {
                val provider = object : VolumeProvider(VOLUME_CONTROL_ABSOLUTE, 100, targetVol) {
                    override fun onAdjustVolume(direction: Int) {
                        if (direction == 0) return
                        val delta = if (direction > 0) VOLUME_STEP else -VOLUME_STEP
                        val next = (LanBeamBridgeRuntime.pcVolumePercent + delta).coerceIn(0, 100)
                        LanBeamBridgeRuntime.pcVolumePercent = next
                        currentVolume = next
                        LanBeamBridgeRuntime.dispatchBridgeCommand(
                            mapOf(
                                "action" to "volume_set",
                                "volumePercent" to next
                            )
                        )
                    }

                    override fun onSetVolumeTo(volume: Int) {
                        val next = volume.coerceIn(0, 100)
                        LanBeamBridgeRuntime.pcVolumePercent = next
                        currentVolume = next
                        LanBeamBridgeRuntime.dispatchBridgeCommand(
                            mapOf(
                                "action" to "volume_set",
                                "volumePercent" to next
                            )
                        )
                    }
                }
                volumeProvider = provider
                session.setPlaybackToRemote(provider)
            }
        } else if (volumeProvider != null) {
            volumeProvider = null
            session.setPlaybackToLocal(
                android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPi = PendingIntent.getActivity(
            this,
            100,
            openIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        val pcName = LanBeamBridgeRuntime.activePcName.ifBlank { "LanBeam Bridge" }
        val statusText = if (LanBeamBridgeRuntime.isPcOnline) {
            val base = "${LanBeamBridgeRuntime.playerName} · ${LanBeamBridgeRuntime.playerTitle}"
            if (LanBeamBridgeRuntime.isPrivateListening) "$base · Private Listening" else base
        } else {
            "Offline · Waiting for PC on LAN"
        }
        val subText = if (LanBeamBridgeRuntime.isPcMuted) {
            "Muted"
        } else {
            "Vol ${LanBeamBridgeRuntime.pcVolumePercent.coerceIn(0, 100)}%"
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(R.drawable.ic_notif_lanbeam)
            .setContentTitle(pcName)
            .setContentText(statusText)
            .setSubText(subText)
            .setContentIntent(contentPi)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(
                if (LanBeamBridgeRuntime.lockScreenMediaEnabled) {
                    Notification.VISIBILITY_PUBLIC
                } else {
                    Notification.VISIBILITY_SECRET
                }
            )

        val session = mediaSession
        if (LanBeamBridgeRuntime.lockScreenMediaEnabled && session != null) {
            builder
                .addAction(serviceAction(R.drawable.ic_notif_rewind, "-5s", ACTION_MEDIA_SEEK_BACK, 101))
                .addAction(
                    serviceAction(
                        R.drawable.ic_notif_play_pause,
                        "Play/Pause",
                        ACTION_MEDIA_PLAY_PAUSE,
                        102
                    )
                )
                .addAction(
                    serviceAction(R.drawable.ic_notif_forward, "+5s", ACTION_MEDIA_SEEK_FORWARD, 103)
                )
                .addAction(
                    serviceAction(
                        R.drawable.ic_notif_mute,
                        if (LanBeamBridgeRuntime.isPcMuted) "Unmute" else "Mute",
                        ACTION_MEDIA_MUTE_TOGGLE,
                        104
                    )
                )
            if (LanBeamBridgeRuntime.isPrivateListening) {
                builder.addAction(
                    serviceAction(
                        R.drawable.ic_notif_stop,
                        "Stop Audio",
                        ACTION_STOP_PRIVATE_LISTEN,
                        105
                    )
                )
            } else {
                builder.addAction(
                    serviceAction(
                        R.drawable.ic_notif_wake,
                        "Wake Screen",
                        ACTION_WAKE_SCREEN,
                        106
                    )
                )
            }

            builder.style = Notification.MediaStyle()
                .setMediaSession(session.sessionToken)
                .setShowActionsInCompactView(0, 1, 2)
        } else {
            builder.addAction(
                serviceAction(R.drawable.ic_notif_stop, "Stop Bridge", ACTION_STOP_SERVICE, 109)
            )
        }

        return builder.build()
    }

    private fun serviceAction(
        iconRes: Int,
        label: String,
        action: String,
        reqCode: Int
    ): Notification.Action {
        val intent = Intent(this, LanBeamBridgeService::class.java).apply {
            this.action = action
        }
        val pi = PendingIntent.getService(
            this,
            reqCode,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return Notification.Action.Builder(iconRes, label, pi).build()
    }

    private fun startForegroundCompat(notification: Notification) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val type = if (LanBeamBridgeRuntime.isPrivateListening) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                } else {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                }
                startForeground(NOTIFICATION_ID, notification, type)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                    )
                    return
                } catch (_: Exception) {
                }
            }
            try {
                startForeground(NOTIFICATION_ID, notification)
            } catch (_: Exception) {
                stopSelf()
            }
        }
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
    }

    private fun acquireLocks() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null && wakeLock == null) {
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "LanBeam:BridgeWakeLock")
                    .apply { setReferenceCounted(false); acquire() }
            }
        } catch (_: Exception) {
        }
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null && wifiLock == null) {
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "LanBeam:BridgeWifiLock")
                    .apply { setReferenceCounted(false); acquire() }
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {
        }
        wifiLock = null
    }

    override fun onDestroy() {
        LanBeamBridgeRuntime.isServiceRunning = false
        if (!stopDispatched && LanBeamBridgeRuntime.isPrivateListening) {
            stopDispatched = true
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "stop_service"))
        }
        LanBeamBridgeRuntime.stopAudioPlayback()
        LanBeamBridgeRuntime.isPrivateListening = false
        LanBeamBridgeRuntime.clearContinuityHooksIfIdle()
        LanBeamBridgeRuntime.requestTileUpdates(this)
        try {
            mediaSession?.isActive = false
            mediaSession?.release()
        } catch (_: Exception) {
        }
        mediaSession = null
        volumeProvider = null
        releaseLocks()
        super.onDestroy()
    }
}
