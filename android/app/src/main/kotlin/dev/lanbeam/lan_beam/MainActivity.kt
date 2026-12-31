package dev.lanbeam.lan_beam

import android.Manifest
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaRecorder
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.Settings
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val TELEMETRY_CHANNEL = "dev.lanbeam.lan_beam/telemetry"
        private const val CONTINUITY_CHANNEL = "dev.lanbeam.lan_beam/continuity"
        private const val CONTINUITY_EVENTS_CHANNEL = "dev.lanbeam.lan_beam/continuity_events"
        private const val CAPTURE_CHANNEL = "dev.lanbeam.lan_beam/capture"
        private const val CAPTURE_EVENTS_CHANNEL = "dev.lanbeam.lan_beam/capture_events"
        private const val CLIPBOARD_CHANNEL = "dev.lanbeam.lan_beam/clipboard"
        private const val BRIDGE_CHANNEL = "dev.lanbeam.lan_beam/bridge"
        private const val BRIDGE_EVENTS_CHANNEL = "dev.lanbeam.lan_beam/bridge_events"
        const val EXTRA_QS_ACTION = "dev.lanbeam.lan_beam.extra.QS_ACTION"
        private const val MAX_CLIPBOARD_IMAGE_BYTES = 10 * 1024 * 1024
        private const val MAX_CLIPBOARD_CACHE_FILES = 10
        private const val REQ_PHONE_STATE = 4507
        private const val REQ_RECORD_AUDIO = 4508
        private const val REQ_CAMERA = 4509
        private const val REQ_POST_NOTIFICATIONS = 4510
        private const val MIC_SAMPLE_RATE = 16000
        private const val MIC_CHUNK_BYTES = 640
        private const val CAM_MIN_FRAME_INTERVAL_MS = 150L
        private const val MAX_CAM_FRAME_BYTES = 1048576
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureEventSink: EventChannel.EventSink? = null
    private var pendingPhoneStateResult: MethodChannel.Result? = null
    private var pendingMicPermResult: MethodChannel.Result? = null
    private var pendingCamPermResult: MethodChannel.Result? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null
    private var pendingClipboardBeamOnFocus: Boolean = false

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
                        LanBeamBridgeRuntime.startLocatorRing(this, durationSec)
                        result.success(true)
                    }
                    "stopLocatorRing" -> {
                        LanBeamBridgeRuntime.stopLocatorRing(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CONTINUITY_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    LanBeamBridgeRuntime.continuityEventSink = events
                    LanBeamBridgeRuntime.ensureContinuityHooks(this@MainActivity)
                }

                override fun onCancel(arguments: Any?) {
                    LanBeamBridgeRuntime.continuityEventSink = null
                    LanBeamBridgeRuntime.clearContinuityHooksIfIdle()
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
                    "startAudioPlayback" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 48000
                        val channels = call.argument<Int>("channels") ?: 2
                        result.success(LanBeamBridgeRuntime.startAudioPlayback(sampleRate, channels))
                    }
                    "writeAudioPcm" -> {
                        val pcm = call.argument<ByteArray>("pcm")
                        if (pcm != null && pcm.isNotEmpty()) {
                            LanBeamBridgeRuntime.writeAudioPcm(pcm)
                        }
                        result.success(true)
                    }
                    "setAudioPlaybackGain" -> {
                        val gain = (call.argument<Double>("gain") ?: 1.0).toFloat().coerceIn(0f, 1f)
                        LanBeamBridgeRuntime.setAudioPlaybackGain(gain)
                        result.success(true)
                    }
                    "stopAudioPlayback" -> {
                        LanBeamBridgeRuntime.stopAudioPlayback()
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
                    if (!LanBeamBridgeRuntime.isServiceRunning) {
                        LanBeamBridgeRuntime.stopAudioPlayback()
                    }
                    stopCamCapture()
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BRIDGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getNotificationPermission" -> {
                        result.success(hasPostNotificationsPermission())
                    }
                    "requestNotificationPermission" -> {
                        if (hasPostNotificationsPermission() ||
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU
                        ) {
                            result.success(true)
                        } else {
                            pendingNotifPermResult?.success(false)
                            pendingNotifPermResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQ_POST_NOTIFICATIONS
                            )
                        }
                    }
                    "startOrUpdateBridge" -> {
                        applyBridgeRuntimeArgs(call)

                        val started = try {
                            val svcIntent = Intent(this, LanBeamBridgeService::class.java).apply {
                                action = LanBeamBridgeService.ACTION_START_OR_UPDATE
                            }
                            ContextCompat.startForegroundService(this, svcIntent)
                            true
                        } catch (_: Exception) {
                            false
                        }
                        LanBeamBridgeRuntime.requestTileUpdates(this)
                        result.success(started)
                    }
                    "syncRuntimeState" -> {
                        applyBridgeRuntimeArgs(call)
                        LanBeamBridgeRuntime.requestTileUpdates(this)
                        result.success(true)
                    }
                    "moveToBackground" -> {
                        result.success(moveTaskToBack(true))
                    }
                    "stopBridge" -> {
                        try {
                            stopService(Intent(this, LanBeamBridgeService::class.java))
                        } catch (_: Exception) {
                        }
                        LanBeamBridgeRuntime.isServiceRunning = false
                        LanBeamBridgeRuntime.requestTileUpdates(this)
                        result.success(true)
                    }
                    "isBridgeRunning" -> {
                        result.success(LanBeamBridgeRuntime.isServiceRunning)
                    }
                    "vibrateWakePulse" -> {
                        LanBeamBridgeRuntime.vibrateWakePulse(this)
                        result.success(true)
                    }
                    "openBatteryOptimizationSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                            startActivity(intent)
                        } catch (_: Exception) {
                            val fallback = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.fromParts("package", packageName, null)
                            }
                            startActivity(fallback)
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, BRIDGE_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    LanBeamBridgeRuntime.bridgeEventSink = events
                    if (events != null) {
                        LanBeamBridgeRuntime.flushPendingBridgeCommands(events)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    LanBeamBridgeRuntime.bridgeEventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLIPBOARD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "readClipboardImage" -> {
                        result.success(readClipboardImage())
                    }
                    "writeClipboardImage" -> {
                        val png = call.argument<ByteArray>("png")
                        if (png == null || png.isEmpty() || png.size > MAX_CLIPBOARD_IMAGE_BYTES) {
                            result.success(false)
                        } else {
                            result.success(writeClipboardImage(png))
                        }
                    }
                    "normalizeImageToPng" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(null)
                        } else {
                            result.success(normalizeImageToPng(bytes))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun readClipboardImage(): Map<String, Any>? {
        return try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = cm.primaryClip ?: return null
            if (clip.itemCount <= 0) return null
            val uri = clip.getItemAt(0).uri ?: return null
            val mime = contentResolver.getType(uri) ?: ""
            if (!mime.startsWith("image/", ignoreCase = true) && !clip.description.hasMimeType("image/*")) {
                return null
            }
            val bitmap = contentResolver.openInputStream(uri)?.use { input ->
                BitmapFactory.decodeStream(input)
            } ?: return null
            val scaled = if (bitmap.width > 4096 || bitmap.height > 4096) {
                val ratio = minOf(4096f / bitmap.width, 4096f / bitmap.height)
                val nw = (bitmap.width * ratio).toInt().coerceAtLeast(1)
                val nh = (bitmap.height * ratio).toInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(bitmap, nw, nh, true)
            } else {
                bitmap
            }
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.PNG, 100, out)
            val bytes = out.toByteArray()
            if (bytes.isEmpty() || bytes.size > MAX_CLIPBOARD_IMAGE_BYTES) return null
            mapOf(
                "png" to bytes,
                "width" to scaled.width,
                "height" to scaled.height
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun normalizeImageToPng(rawBytes: ByteArray): Map<String, Any>? {
        return try {
            val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size) ?: return null
            val scaled = if (bitmap.width > 4096 || bitmap.height > 4096) {
                val ratio = minOf(4096f / bitmap.width, 4096f / bitmap.height)
                val nw = (bitmap.width * ratio).toInt().coerceAtLeast(1)
                val nh = (bitmap.height * ratio).toInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(bitmap, nw, nh, true)
            } else {
                bitmap
            }
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.PNG, 100, out)
            val bytes = out.toByteArray()
            if (bytes.isEmpty() || bytes.size > MAX_CLIPBOARD_IMAGE_BYTES) return null
            mapOf(
                "png" to bytes,
                "width" to scaled.width,
                "height" to scaled.height
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun writeClipboardImage(pngBytes: ByteArray): Boolean {
        return try {
            val dir = File(cacheDir, "clipboard_images")
            if (!dir.exists()) dir.mkdirs()
            val files = dir.listFiles()?.sortedBy { it.lastModified() } ?: emptyList()
            if (files.size >= MAX_CLIPBOARD_CACHE_FILES) {
                files.take(files.size - MAX_CLIPBOARD_CACHE_FILES + 1).forEach { it.delete() }
            }
            val outFile = File(dir, "lanbeam_${System.nanoTime()}.png")
            outFile.writeBytes(pngBytes)
            val uri = FileProvider.getUriForFile(
                this,
                "${packageName}.clipboard_provider",
                outFile
            )
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newUri(contentResolver, "LanBeam Image", uri))
            true
        } catch (_: Exception) {
            false
        }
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

    private fun hasPostNotificationsPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleQsIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleQsIntent(intent)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && pendingClipboardBeamOnFocus) {
            pendingClipboardBeamOnFocus = false
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "beam_clipboard"))
        }
    }

    private fun handleQsIntent(intent: Intent?) {
        val action = intent?.getStringExtra(EXTRA_QS_ACTION)?.takeIf { it.isNotBlank() } ?: return
        intent.removeExtra(EXTRA_QS_ACTION)
        if (action == "beam_clipboard") {
            if (hasWindowFocus()) {
                LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "beam_clipboard"))
            } else {
                pendingClipboardBeamOnFocus = true
            }
        } else {
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to action))
        }
    }

    private fun applyBridgeRuntimeArgs(call: MethodCall) {
        LanBeamBridgeRuntime.activePcName =
            call.argument<String>("activePcName") ?: "LanBeam"
        LanBeamBridgeRuntime.isPcOnline =
            call.argument<Boolean>("isPcOnline") ?: false
        LanBeamBridgeRuntime.playerName =
            call.argument<String>("playerName") ?: "PC Media"
        LanBeamBridgeRuntime.playerTitle =
            call.argument<String>("playerTitle") ?: "Ready"
        LanBeamBridgeRuntime.pcVolumePercent =
            (call.argument<Int>("volumePercent") ?: 50).coerceIn(0, 100)
        LanBeamBridgeRuntime.isPcMuted =
            call.argument<Boolean>("isMuted") ?: false
        LanBeamBridgeRuntime.isPrivateListening =
            call.argument<Boolean>("isPrivateListening") ?: false
        LanBeamBridgeRuntime.lockScreenMediaEnabled =
            call.argument<Boolean>("lockScreenMediaEnabled") ?: true
        LanBeamBridgeRuntime.volumeRockerControlsPc =
            call.argument<Boolean>("volumeRockerControlsPc") ?: false
    }

    override fun onResume() {
        super.onResume()
        LanBeamBridgeRuntime.dispatchIfListening(mapOf("action" to "refresh_permissions"))
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (LanBeamBridgeRuntime.volumeRockerControlsPc && LanBeamBridgeRuntime.isPcOnline) {
            val delta = when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP -> 5
                KeyEvent.KEYCODE_VOLUME_DOWN -> -5
                else -> 0
            }
            if (delta != 0) {
                val next = (LanBeamBridgeRuntime.pcVolumePercent + delta).coerceIn(0, 100)
                LanBeamBridgeRuntime.pcVolumePercent = next
                LanBeamBridgeRuntime.dispatchBridgeCommand(
                    mapOf(
                        "action" to "volume_set",
                        "volumePercent" to next
                    )
                )
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (LanBeamBridgeRuntime.volumeRockerControlsPc && LanBeamBridgeRuntime.isPcOnline) {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
                return true
            }
        }
        return super.onKeyUp(keyCode, event)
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
            REQ_POST_NOTIFICATIONS -> {
                pendingNotifPermResult?.success(granted)
                pendingNotifPermResult = null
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
        pendingNotifPermResult?.success(false)
        pendingNotifPermResult = null
        stopMicCapture()
        stopCamCapture()
        super.onDestroy()
        if (!isChangingConfigurations && LanBeamBridgeRuntime.bridgeEventSink == null) {
            if (LanBeamBridgeRuntime.isServiceRunning) {
                try {
                    stopService(Intent(this, LanBeamBridgeService::class.java))
                } catch (_: Exception) {
                }
                LanBeamBridgeRuntime.isServiceRunning = false
            }
            LanBeamBridgeRuntime.isPcOnline = false
            LanBeamBridgeRuntime.isPrivateListening = false
            LanBeamBridgeRuntime.stopAudioPlayback()
            LanBeamBridgeRuntime.clearContinuityHooksIfIdle()
            LanBeamBridgeRuntime.stopLocatorRing(this, emitIdle = false)
            LanBeamBridgeRuntime.requestTileUpdates(this)
        }
    }
}
