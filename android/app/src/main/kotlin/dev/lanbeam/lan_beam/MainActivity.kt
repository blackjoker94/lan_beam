package dev.lanbeam.lan_beam

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaRecorder
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.Settings
import android.telephony.TelephonyManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val TELEMETRY_CHANNEL = "dev.lanbeam.lan_beam/telemetry"
        private const val CONTINUITY_CHANNEL = "dev.lanbeam.lan_beam/continuity"
        private const val CONTINUITY_EVENTS_CHANNEL = "dev.lanbeam.lan_beam/continuity_events"
        private const val CAPTURE_CHANNEL = "dev.lanbeam.lan_beam/capture"
        private const val CAPTURE_EVENTS_CHANNEL = "dev.lanbeam.lan_beam/capture_events"
        private const val REQ_PHONE_STATE = 4507
        private const val REQ_RECORD_AUDIO = 4508
        private const val REQ_CAMERA = 4509
        private const val MIC_SAMPLE_RATE = 16000
        private const val MIC_CHUNK_BYTES = 640
        private const val CAM_MIN_FRAME_INTERVAL_MS = 150L
        private const val MAX_CAM_FRAME_BYTES = 1048576
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var captureEventSink: EventChannel.EventSink? = null
    private var phoneStateReceiver: BroadcastReceiver? = null
    private var locatorRingtone: Ringtone? = null
    private var previousAlarmVolume: Int? = null
    private var stopRingRunnable: Runnable? = null
    private var pendingPhoneStateResult: MethodChannel.Result? = null
    private var pendingMicPermResult: MethodChannel.Result? = null
    private var pendingCamPermResult: MethodChannel.Result? = null

    private val micRunning = AtomicBoolean(false)
    private var micThread: Thread? = null
    private var audioRecord: AudioRecord? = null

    private var camThread: HandlerThread? = null
    private var camHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var lastCamFrameAtMs: Long = 0L

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TELEMETRY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBatteryStatus" -> {
                        val bm = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
                        val intent = registerReceiver(
                            null,
                            IntentFilter(Intent.ACTION_BATTERY_CHANGED)
                        )
                        val rawCapacity = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
                        val percent = if (rawCapacity in 0..100) {
                            rawCapacity
                        } else {
                            val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                            val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
                            if (level >= 0 && scale > 0) ((level * 100) / scale).coerceIn(0, 100) else null
                        }
                        if (percent == null) {
                            result.success(null)
                        } else {
                            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
                            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                                status == BatteryManager.BATTERY_STATUS_FULL
                            result.success(
                                mapOf(
                                    "percent" to percent,
                                    "isCharging" to isCharging
                                )
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CONTINUITY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPermissionsStatus" -> {
                        result.success(
                            mapOf(
                                "phoneStateGranted" to hasPhoneStatePermission(),
                                "notificationAccessGranted" to hasNotificationListenerAccess()
                            )
                        )
                    }
                    "requestPhoneStatePermission" -> {
                        if (hasPhoneStatePermission()) {
                            result.success(true)
                        } else {
                            pendingPhoneStateResult?.success(false)
                            pendingPhoneStateResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.READ_PHONE_STATE),
                                REQ_PHONE_STATE
                            )
                        }
                    }
                    "openNotificationAccessSettings" -> {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                        startActivity(intent)
                        result.success(true)
                    }
                    "startLocatorRing" -> {
                        val rawDuration = call.argument<Int>("durationSec") ?: 20
                        val durationSec = rawDuration.coerceIn(1, 60)
                        startLocatorRing(durationSec)
                        result.success(true)
                    }
                    "stopLocatorRing" -> {
                        stopLocatorRing()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CONTINUITY_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    registerPhoneStateReceiver()
                    LanBeamNotificationListenerService.onNotificationReceived = { payload ->
                        eventSink?.success(
                            mapOf(
                                "type" to "notification",
                                "payload" to payload
                            )
                        )
                    }
                }

                override fun onCancel(arguments: Any?) {
                    LanBeamNotificationListenerService.onNotificationReceived = null
                    unregisterPhoneStateReceiver()
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAPTURE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCapturePermissions" -> {
                        result.success(
                            mapOf(
                                "micGranted" to hasRecordAudioPermission(),
                                "cameraGranted" to hasCameraPermission()
                            )
                        )
                    }
                    "requestMicPermission" -> {
                        if (hasRecordAudioPermission()) {
                            result.success(true)
                        } else {
                            pendingMicPermResult?.success(false)
                            pendingMicPermResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_RECORD_AUDIO
                            )
                        }
                    }
                    "requestCameraPermission" -> {
                        if (hasCameraPermission()) {
                            result.success(true)
                        } else {
                            pendingCamPermResult?.success(false)
                            pendingCamPermResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.CAMERA),
                                REQ_CAMERA
                            )
                        }
                    }
                    "startMicCapture" -> {
                        if (!hasRecordAudioPermission()) {
                            result.error("PERMISSION_DENIED", "Microphone permission required.", null)
                        } else {
                            val ok = startMicCapture()
                            result.success(ok)
                        }
                    }
                    "stopMicCapture" -> {
                        stopMicCapture()
                        result.success(true)
                    }
                    "startCamCapture" -> {
                        if (!hasCameraPermission()) {
                            result.error("PERMISSION_DENIED", "Camera permission required.", null)
                        } else {
                            val facing = call.argument<String>("facing") ?: "back"
                            val ok = startCamCapture(facing == "front")
                            result.success(ok)
                        }
                    }
                    "stopCamCapture" -> {
                        stopCamCapture()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CAPTURE_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    captureEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    captureEventSink = null
                    stopMicCapture()
                    stopCamCapture()
                }
            })
    }

    private fun hasPhoneStatePermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED

    private fun hasRecordAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

    private fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    private fun startMicCapture(): Boolean {
        stopMicCapture()
        return try {
            val minBuf = AudioRecord.getMinBufferSize(
                MIC_SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) return false
            val recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                MIC_SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minBuf, 4096)
            )
            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                recorder.release()
                return false
            }
            audioRecord = recorder
            micRunning.set(true)
            recorder.startRecording()
            val thread = Thread({
                val buf = ByteArray(MIC_CHUNK_BYTES)
                while (micRunning.get()) {
                    val read = recorder.read(buf, 0, buf.size)
                    if (read > 1) {
                        val evenLen = if (read % 2 == 0) read else read - 1
                        val copy = buf.copyOf(evenLen)
                        mainHandler.post {
                            captureEventSink?.success(
                                mapOf(
                                    "type" to "mic_pcm",
                                    "sampleRate" to MIC_SAMPLE_RATE,
                                    "pcm" to copy
                                )
                            )
                        }
                    }
                }
            }, "LanBeamMicCapture")
            thread.isDaemon = true
            micThread = thread
            thread.start()
            true
        } catch (_: Exception) {
            stopMicCapture()
            false
        }
    }

    private fun stopMicCapture() {
        micRunning.set(false)
        try {
            micThread?.join(250)
        } catch (_: Exception) {
        }
        micThread = null
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
    }

    @SuppressLint("MissingPermission")
    private fun startCamCapture(useFront: Boolean): Boolean {
        stopCamCapture()
        return try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val desiredFacing = if (useFront) {
                CameraCharacteristics.LENS_FACING_FRONT
            } else {
                CameraCharacteristics.LENS_FACING_BACK
            }
            val camId = manager.cameraIdList.firstOrNull { id ->
                val chars = manager.getCameraCharacteristics(id)
                chars.get(CameraCharacteristics.LENS_FACING) == desiredFacing
            } ?: manager.cameraIdList.firstOrNull() ?: return false

            val thread = HandlerThread("LanBeamCamCapture")
            thread.start()
            val handler = Handler(thread.looper)
            camThread = thread
            camHandler = handler
            lastCamFrameAtMs = 0L

            val reader = ImageReader.newInstance(640, 480, ImageFormat.JPEG, 2)
            reader.setOnImageAvailableListener({ r ->
                val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    if (now - lastCamFrameAtMs < CAM_MIN_FRAME_INTERVAL_MS) return@setOnImageAvailableListener
                    val plane = img.planes.firstOrNull() ?: return@setOnImageAvailableListener
                    val buffer = plane.buffer
                    val size = buffer.remaining()
                    if (size < 2 || size > MAX_CAM_FRAME_BYTES) return@setOnImageAvailableListener
                    val jpeg = ByteArray(size)
                    buffer.get(jpeg)
                    val w = img.width
                    val h = img.height
                    lastCamFrameAtMs = now
                    mainHandler.post {
                        captureEventSink?.success(
                            mapOf(
                                "type" to "cam_frame",
                                "jpeg" to jpeg,
                                "width" to w,
                                "height" to h
                            )
                        )
                    }
                } catch (_: Exception) {
                } finally {
                    img.close()
                }
            }, handler)
            imageReader = reader

            manager.openCamera(
                camId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        cameraDevice = device
                        try {
                            val req = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                            req.addTarget(reader.surface)
                            @Suppress("DEPRECATION")
                            device.createCaptureSession(
                                listOf(reader.surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        captureSession = session
                                        try {
                                            session.setRepeatingRequest(req.build(), null, handler)
                                        } catch (_: Exception) {
                                        }
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        stopCamCapture()
                                    }
                                },
                                handler
                            )
                        } catch (_: Exception) {
                            stopCamCapture()
                        }
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        device.close()
                        stopCamCapture()
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        device.close()
                        stopCamCapture()
                    }
                },
                handler
            )
            true
        } catch (_: Exception) {
            stopCamCapture()
            false
        }
    }

    private fun stopCamCapture() {
        try {
            captureSession?.close()
        } catch (_: Exception) {
        }
        captureSession = null
        try {
            cameraDevice?.close()
        } catch (_: Exception) {
        }
        cameraDevice = null
        try {
            imageReader?.close()
        } catch (_: Exception) {
        }
        imageReader = null
        try {
            camThread?.quitSafely()
        } catch (_: Exception) {
        }
        camThread = null
        camHandler = null
    }

    private fun hasNotificationListenerAccess(): Boolean {
        val enabled = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners"
        ) ?: return false
        val flat = ComponentName(this, LanBeamNotificationListenerService::class.java)
            .flattenToString()
        return enabled.split(":").any { it.equals(flat, ignoreCase = true) }
    }

    private fun registerPhoneStateReceiver() {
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
                eventSink?.success(
                    mapOf(
                        "type" to "call_state",
                        "state" to mapped
                    )
                )
            }
        }
        val filter = IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
        phoneStateReceiver = receiver
    }

    private fun unregisterPhoneStateReceiver() {
        val receiver = phoneStateReceiver ?: return
        try {
            unregisterReceiver(receiver)
        } catch (_: Exception) {
        }
        phoneStateReceiver = null
    }

    private fun startLocatorRing(durationSec: Int) {
        stopLocatorRing(emitIdle = false)

        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val currentVol = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            previousAlarmVolume = currentVol
            val targetVol = ((maxVol * 4) / 5).coerceAtLeast(1)
            if (currentVol < targetVol) {
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, targetVol, 0)
            }

            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val ringtone = RingtoneManager.getRingtone(applicationContext, uri)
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

            eventSink?.success(
                mapOf(
                    "type" to "locator_state",
                    "ringing" to true
                )
            )

            val runnable = Runnable { stopLocatorRing(emitIdle = true) }
            stopRingRunnable = runnable
            mainHandler.postDelayed(runnable, durationSec * 1000L)
        } catch (_: Exception) {
            stopLocatorRing(emitIdle = true)
        }
    }

    private fun stopLocatorRing(emitIdle: Boolean = true) {
        stopRingRunnable?.let { mainHandler.removeCallbacks(it) }
        stopRingRunnable = null

        try {
            locatorRingtone?.stop()
        } catch (_: Exception) {
        }
        locatorRingtone = null

        previousAlarmVolume?.let { prev ->
            try {
                val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, prev, 0)
            } catch (_: Exception) {
            }
        }
        previousAlarmVolume = null

        if (emitIdle) {
            eventSink?.success(
                mapOf(
                    "type" to "locator_state",
                    "ringing" to false
                )
            )
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQ_PHONE_STATE -> {
                pendingPhoneStateResult?.success(granted)
                pendingPhoneStateResult = null
            }
            REQ_RECORD_AUDIO -> {
                pendingMicPermResult?.success(granted)
                pendingMicPermResult = null
            }
            REQ_CAMERA -> {
                pendingCamPermResult?.success(granted)
                pendingCamPermResult = null
            }
        }
    }

    override fun onDestroy() {
        pendingPhoneStateResult?.success(false)
        pendingPhoneStateResult = null
        pendingMicPermResult?.success(false)
        pendingMicPermResult = null
        pendingCamPermResult?.success(false)
        pendingCamPermResult = null
        stopMicCapture()
        stopCamCapture()
        LanBeamNotificationListenerService.onNotificationReceived = null
        unregisterPhoneStateReceiver()
        stopLocatorRing(emitIdle = false)
        super.onDestroy()
    }
}
