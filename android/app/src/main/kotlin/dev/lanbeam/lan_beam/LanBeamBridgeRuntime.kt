package dev.lanbeam.lan_beam

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.service.quicksettings.TileService
import android.telephony.TelephonyManager
import dev.lanbeam.lan_beam.tiles.BeamClipboardTileService
import dev.lanbeam.lan_beam.tiles.PlayPauseTileService
import dev.lanbeam.lan_beam.tiles.PrivateListenTileService
import dev.lanbeam.lan_beam.tiles.WakePcTileService
import io.flutter.plugin.common.EventChannel
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Process-scoped state and persistent audio/continuity runtime shared across
 * [MainActivity], [LanBeamBridgeService], [LanBeamNotificationListenerService],
 * and Quick Settings [TileService] components.
 */
object LanBeamBridgeRuntime {
    private const val MAX_PENDING_COMMANDS = 16
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile var isServiceRunning: Boolean = false
    @Volatile var activePcName: String = "LanBeam"
    @Volatile var isPcOnline: Boolean = false
    @Volatile var playerName: String = "PC Media"
    @Volatile var playerTitle: String = "Ready"
    @Volatile var pcVolumePercent: Int = 50
    @Volatile var isPcMuted: Boolean = false
    @Volatile var isPrivateListening: Boolean = false
    @Volatile var lockScreenMediaEnabled: Boolean = true
    @Volatile var volumeRockerControlsPc: Boolean = false

    @Volatile var bridgeEventSink: EventChannel.EventSink? = null
    @Volatile var continuityEventSink: EventChannel.EventSink? = null

    private val pendingBridgeCommands = ConcurrentLinkedQueue<Map<String, Any>>()

    private var phoneStateReceiver: BroadcastReceiver? = null
    private var receiverAppContext: Context? = null
    private var locatorRingtone: Ringtone? = null
    private var previousAlarmVolume: Int? = null
    private var stopRingRunnable: Runnable? = null

    private val audioPlayRunning = AtomicBoolean(false)
    private var audioPlayThread: Thread? = null
    private var audioTrack: AudioTrack? = null
    private var audioPlayQueue: ArrayBlockingQueue<ByteArray>? = null
    @Volatile private var audioPlaybackGain: Float = 1.0f

    fun dispatchBridgeCommand(command: Map<String, Any>) {
        mainHandler.post {
            val sink = bridgeEventSink
            if (sink != null) {
                sink.success(command)
            } else {
                while (pendingBridgeCommands.size >= MAX_PENDING_COMMANDS) {
                    pendingBridgeCommands.poll()
                }
                pendingBridgeCommands.offer(command)
            }
        }
    }

    fun dispatchIfListening(command: Map<String, Any>) {
        mainHandler.post {
            bridgeEventSink?.success(command)
        }
    }

    fun flushPendingBridgeCommands(sink: EventChannel.EventSink) {
        mainHandler.post {
            while (true) {
                val cmd = pendingBridgeCommands.poll() ?: break
                sink.success(cmd)
            }
        }
    }

    fun ensureContinuityHooks(context: Context) {
        val appCtx = context.applicationContext
        LanBeamNotificationListenerService.onNotificationReceived = { payload ->
            mainHandler.post {
                continuityEventSink?.success(
                    mapOf(
                        "type" to "notification",
                        "payload" to payload
                    )
                )
            }
        }
        registerPhoneStateReceiver(appCtx)
    }

    fun clearContinuityHooksIfIdle() {
        if (isServiceRunning || continuityEventSink != null) return
        LanBeamNotificationListenerService.onNotificationReceived = null
        unregisterPhoneStateReceiver()
    }

    private fun registerPhoneStateReceiver(appCtx: Context) {
        if (phoneStateReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
                val rawState = intent.getStringExtra(TelephonyManager.EXTRA_STATE) ?: return
                val mapped = when (rawState) {
                    TelephonyManager.EXTRA_STATE_RINGING -> "ringing"
                    TelephonyManager.EXTRA_STATE_OFFHOOK -> "offhook"
                    else -> "idle"
                }
                mainHandler.post {
                    continuityEventSink?.success(
                        mapOf(
                            "type" to "call_state",
                            "state" to mapped
                        )
                    )
                }
            }
        }
        val filter = IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appCtx.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appCtx.registerReceiver(receiver, filter)
            }
            phoneStateReceiver = receiver
            receiverAppContext = appCtx
        } catch (_: Exception) {
        }
    }

    private fun unregisterPhoneStateReceiver() {
        val receiver = phoneStateReceiver ?: return
        val ctx = receiverAppContext
        try {
            ctx?.unregisterReceiver(receiver)
        } catch (_: Exception) {
        }
        phoneStateReceiver = null
        receiverAppContext = null
    }

    fun startLocatorRing(context: Context, durationSec: Int) {
        val appCtx = context.applicationContext
        stopLocatorRing(appCtx, emitIdle = false)

        try {
            val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val currentVol = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            previousAlarmVolume = currentVol
            val targetVol = ((maxVol * 4) / 5).coerceAtLeast(1)
            if (currentVol < targetVol) {
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, targetVol, 0)
            }

            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val ringtone = RingtoneManager.getRingtone(appCtx, uri)
            if (ringtone != null) {
                ringtone.audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    ringtone.isLooping = true
                }
                ringtone.play()
                locatorRingtone = ringtone
            }

            mainHandler.post {
                continuityEventSink?.success(
                    mapOf(
                        "type" to "locator_state",
                        "ringing" to true
                    )
                )
            }

            val runnable = Runnable { stopLocatorRing(appCtx, emitIdle = true) }
            stopRingRunnable = runnable
            mainHandler.postDelayed(runnable, durationSec.coerceIn(1, 60) * 1000L)
        } catch (_: Exception) {
            stopLocatorRing(appCtx, emitIdle = true)
        }
    }

    fun stopLocatorRing(context: Context, emitIdle: Boolean = true) {
        val appCtx = context.applicationContext
        stopRingRunnable?.let { mainHandler.removeCallbacks(it) }
        stopRingRunnable = null

        try {
            locatorRingtone?.stop()
        } catch (_: Exception) {
        }
        locatorRingtone = null

        previousAlarmVolume?.let { prev ->
            try {
                val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, prev, 0)
            } catch (_: Exception) {
            }
        }
        previousAlarmVolume = null

        if (emitIdle) {
            mainHandler.post {
                continuityEventSink?.success(
                    mapOf(
                        "type" to "locator_state",
                        "ringing" to false
                    )
                )
            }
        }
    }

    @Synchronized
    fun startAudioPlayback(sampleRate: Int, channels: Int): Boolean {
        stopAudioPlayback()
        return try {
            val chMask = if (channels <= 1) {
                AudioFormat.CHANNEL_OUT_MONO
            } else {
                AudioFormat.CHANNEL_OUT_STEREO
            }
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                chMask,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) return false
            val bufSize = maxOf(minBuf * 2, 7680)
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
            val fmt = AudioFormat.Builder()
                .setSampleRate(sampleRate)
                .setChannelMask(chMask)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .build()
            val builder = AudioTrack.Builder()
                .setAudioAttributes(attrs)
                .setAudioFormat(fmt)
                .setBufferSizeInBytes(bufSize)
                .setTransferMode(AudioTrack.MODE_STREAM)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                builder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            }
            val track = builder.build()
            if (track.state != AudioTrack.STATE_INITIALIZED) {
                track.release()
                return false
            }
            val queue = ArrayBlockingQueue<ByteArray>(6)
            audioTrack = track
            audioPlayQueue = queue
            audioPlayRunning.set(true)
            track.setVolume(audioPlaybackGain)
            track.play()

            val thread = Thread({
                while (audioPlayRunning.get()) {
                    try {
                        val chunk = queue.take()
                        if (!audioPlayRunning.get()) break
                        track.write(chunk, 0, chunk.size)
                    } catch (_: InterruptedException) {
                        break
                    } catch (_: Exception) {
                    }
                }
            }, "LanBeamAudioPlayback")
            thread.isDaemon = true
            audioPlayThread = thread
            thread.start()
            true
        } catch (_: Exception) {
            stopAudioPlayback()
            false
        }
    }

    fun writeAudioPcm(pcm: ByteArray) {
        val queue = audioPlayQueue ?: return
        if (!audioPlayRunning.get()) return
        if (!queue.offer(pcm)) {
            queue.poll()
            queue.offer(pcm)
        }
    }

    fun setAudioPlaybackGain(gain: Float) {
        val clamped = gain.coerceIn(0f, 1f)
        audioPlaybackGain = clamped
        try {
            audioTrack?.setVolume(clamped)
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun stopAudioPlayback() {
        audioPlayRunning.set(false)
        audioPlayThread?.interrupt()
        try {
            audioPlayThread?.join(250)
        } catch (_: Exception) {
        }
        audioPlayThread = null
        audioPlayQueue?.clear()
        audioPlayQueue = null
        try {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.stop()
        } catch (_: Exception) {
        }
        try {
            audioTrack?.release()
        } catch (_: Exception) {
        }
        audioTrack = null
    }

    fun vibrateWakePulse(context: Context) {
        try {
            val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            } ?: return
            if (!vibrator.hasVibrator()) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val timings = longArrayOf(0, 35, 45, 55)
                val amplitudes = intArrayOf(0, 220, 0, 255)
                vibrator.vibrate(VibrationEffect.createWaveform(timings, amplitudes, -1))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(longArrayOf(0, 35, 45, 55), -1)
            }
        } catch (_: Exception) {
        }
    }

    fun vibrateLightClick(context: Context) {
        try {
            val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            } ?: return
            if (!vibrator.hasVibrator()) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createOneShot(25, VibrationEffect.DEFAULT_AMPLITUDE))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(25)
            }
        } catch (_: Exception) {
        }
    }

    fun requestTileUpdates(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val appCtx = context.applicationContext
        val classes = listOf(
            PlayPauseTileService::class.java,
            PrivateListenTileService::class.java,
            BeamClipboardTileService::class.java,
            WakePcTileService::class.java
        )
        for (cls in classes) {
            try {
                TileService.requestListeningState(appCtx, ComponentName(appCtx, cls))
            } catch (_: Exception) {
            }
        }
    }
}
