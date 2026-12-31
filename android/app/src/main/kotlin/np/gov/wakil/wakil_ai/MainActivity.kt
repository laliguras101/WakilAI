package np.gov.wakil.wakil_ai

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.graphics.YuvImage
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.Image
import android.media.ImageReader
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import android.util.Log
import android.util.Size
import android.print.PrintAttributes
import android.print.PrintManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.view.Surface
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val SPEECH_CHANNEL = "np.gov.wakil.wakil_ai/speech"
        private const val LIVE_AUDIO_CHANNEL = "np.gov.wakil.wakil_ai/live_audio"
        private const val APP_UPDATE_CHANNEL = "np.gov.wakil.wakil_ai/app_update"
        private const val NETWORK_EVENT_CHANNEL = "np.gov.wakil.wakil_ai/network"
        private const val RECORD_AUDIO_REQUEST_CODE = 4102
        private const val CAMERA_REQUEST_CODE = 4103
        private const val PICK_FILE_REQUEST_CODE = 4104
        private const val MAX_PICKED_FILE_BYTES = 12 * 1024 * 1024 // 12 MB
        private const val VIDEO_FRAME_INTERVAL_MS = 1000L

        // Gemini Live PCM formats: 16 kHz mono PCM16 up, 24 kHz mono PCM16 down.
        private const val LIVE_INPUT_SAMPLE_RATE = 16000
        private const val LIVE_OUTPUT_SAMPLE_RATE = 24000
        private const val LIVE_CHUNK_BYTES = 1280 // 40 ms @ 16 kHz PCM16 mono
    }

    private var speechChannel: MethodChannel? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingCameraPermissionResult: MethodChannel.Result? = null
    private var pendingFilePickResult: MethodChannel.Result? = null

    private var liveAudioChannel: MethodChannel? = null
    private var appUpdateChannel: MethodChannel? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val updateExecutor = Executors.newSingleThreadExecutor()
    private val updateDownloading = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val liveCaptureThreadLock = Any()
    @Volatile private var liveCapturing = false
    @Volatile private var livePlaying = false
    private var liveRecord: AudioRecord? = null
    private var livePlaybackTrack: AudioTrack? = null
    private var liveCaptureThread: Thread? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var gainControl: AutomaticGainControl? = null
    private var savedAudioMode: Int? = null
    private var savedSpeakerphoneOn: Boolean? = null
    private val livePlaybackExecutor = Executors.newSingleThreadExecutor()
    private val liveStopFlag = AtomicBoolean(false)
    private val playbackGeneration = AtomicInteger(0)
    @Volatile private var loggedFirstVideoFrame = false

    // Native Camera2 live video frame streamer + dynamic SurfaceProducer preview.
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var cameraCaptureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var previewSurfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var cameraSensorOrientation = 90
    private var previewDisplayWidth = 1080
    private var previewDisplayHeight = 1440
    private var previewDisplayRotation = 0
    private var previewShouldMirror = false
    private var useFrontCamera = false
    @Volatile private var liveVideoActive = false
    @Volatile private var lastVideoFrameTimestampMs = 0L
    private val fileExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureNotificationChannel()
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    registerNetworkObserver(events)
                }

                override fun onCancel(arguments: Any?) {
                    unregisterNetworkObserver()
                }
            })
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SPEECH_CHANNEL)
        speechChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    val available = SpeechRecognizer.isRecognitionAvailable(this)
                    if (available && speechRecognizer == null) {
                        ensureRecognizer()
                    }
                    result.success(available)
                }

                "hasPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                    } else {
                        pendingPermissionResult?.success(false)
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            RECORD_AUDIO_REQUEST_CODE
                        )
                    }
                }

                "startListening" -> {
                    val locale = call.argument<String>("locale") ?: "en-US"
                    startSpeechRecognition(locale, result)
                }

                "stopListening" -> {
                    speechRecognizer?.stopListening()
                    result.success(null)
                }

                "cancelListening" -> {
                    speechRecognizer?.cancel()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        configureLiveAudioChannel(flutterEngine)
        configureAppUpdateChannel(flutterEngine)
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            val channel = NotificationChannel(
                "wakil_replies",
                "Wakil Replies",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Alerts when Wakil finishes replying while the app is in the background."
            }
            manager.createNotificationChannel(channel)
        }
    }

    private fun configureAppUpdateChannel(flutterEngine: FlutterEngine) {
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_UPDATE_CHANNEL)
        appUpdateChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersion" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(0)
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "versionName" to (pkgInfo.versionName ?: "0.0.0"),
                                "versionCode" to versionCode
                            )
                        )
                    } catch (e: Exception) {
                        result.error("version_failed", e.message, null)
                    }
                }

                "canInstallPackages" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(allowed)
                }

                "openInstallPermissionSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("settings_failed", e.message, null)
                    }
                }

                "downloadAndInstallApk" -> {
                    val url = call.argument<String>("url")?.trim().orEmpty()
                    val fileName = sanitizeUpdateFileName(
                        call.argument<String>("fileName") ?: "Wakil-update.apk"
                    )
                    val expectedSha = call.argument<String>("sha256")?.trim()?.lowercase().orEmpty()
                    val autoInstall = call.argument<Boolean>("autoInstall") ?: true
                    if (!url.startsWith("https://") && !url.startsWith("http://")) {
                        result.error("invalid_url", "Update URL must use http:// or https://.", null)
                        return@setMethodCallHandler
                    }
                    if (!updateDownloading.compareAndSet(false, true)) {
                        result.error("busy", "An update download is already in progress.", null)
                        return@setMethodCallHandler
                    }
                    updateExecutor.execute {
                        try {
                            val res = downloadVerifyAndMaybeInstallApk(
                                initialUrl = url,
                                fileName = fileName,
                                expectedSha = expectedSha,
                                autoInstall = autoInstall
                            )
                            mainHandler.post { result.success(res) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("update_failed", e.message ?: "Update failed.", null)
                            }
                        } finally {
                            updateDownloading.set(false)
                        }
                    }
                }

                "installCachedApk" -> {
                    val fileName = sanitizeUpdateFileName(
                        call.argument<String>("fileName") ?: "Wakil-update.apk"
                    )
                    val expectedSha = call.argument<String>("sha256")?.trim()?.lowercase().orEmpty()
                    updateExecutor.execute {
                        try {
                            val dir = File(cacheDir, "updates")
                            val apkFile = File(dir, fileName)
                            if (!apkFile.exists() || apkFile.length() == 0L) {
                                mainHandler.post {
                                    result.error("missing_apk", "Downloaded APK not found.", null)
                                }
                                return@execute
                            }
                            if (expectedSha.isNotEmpty()) {
                                val actualSha = computeFileSha256(apkFile)
                                if (actualSha != expectedSha) {
                                    apkFile.delete()
                                    mainHandler.post {
                                        result.error(
                                            "sha256_mismatch",
                                            "Downloaded APK failed integrity check.",
                                            null
                                        )
                                    }
                                    return@execute
                                }
                            }
                            verifyApkPackageMatchesSelf(apkFile)
                            if (!canRequestInstalls()) {
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "status" to "permission_required",
                                            "fileName" to fileName
                                        )
                                    )
                                }
                                return@execute
                            }
                            mainHandler.post {
                                try {
                                    launchApkInstaller(apkFile)
                                    result.success(
                                        mapOf(
                                            "status" to "installing",
                                            "fileName" to fileName
                                        )
                                    )
                                } catch (e: Exception) {
                                    result.error("install_failed", e.message, null)
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("install_failed", e.message, null)
                            }
                        }
                    }
                }

                "clearCachedUpdates" -> {
                    val dir = File(cacheDir, "updates")
                    if (dir.exists()) {
                        dir.listFiles()?.forEach { it.delete() }
                    }
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun sanitizeUpdateFileName(raw: String): String {
        val base = raw.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("""[^A-Za-z0-9._-]+"""), "-")
            .trim('.', '-')
        val withExt = if (base.lowercase().endsWith(".apk")) base else "${base.ifEmpty { "Wakil-update" }}.apk"
        return withExt.take(124)
    }

    private fun canRequestInstalls(): Boolean = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        packageManager.canRequestPackageInstalls()
    } else {
        true
    }

    private fun computeFileSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(64 * 1024)
        FileInputStream(file).use { input ->
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                digest.update(buf, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun verifyApkPackageMatchesSelf(apkFile: File) {
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageArchiveInfo(
                apkFile.absolutePath,
                PackageManager.PackageInfoFlags.of(0)
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageArchiveInfo(apkFile.absolutePath, 0)
        } ?: throw IllegalStateException("Downloaded file is not a valid Android APK.")
        if (info.packageName != packageName) {
            apkFile.delete()
            throw IllegalStateException("APK package mismatch (${info.packageName}). Update aborted.")
        }
    }

    private fun downloadVerifyAndMaybeInstallApk(
        initialUrl: String,
        fileName: String,
        expectedSha: String,
        autoInstall: Boolean
    ): Map<String, Any> {
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        // Clear old cached APKs to keep storage lean.
        updatesDir.listFiles()?.forEach { old ->
            if (old.name != "$fileName.part") {
                old.delete()
            }
        }
        val partFile = File(updatesDir, "$fileName.part")
        val targetFile = File(updatesDir, fileName)
        if (partFile.exists()) partFile.delete()

        var currentUrl = initialUrl
        var connection: HttpURLConnection? = null
        var redirects = 0
        try {
            while (true) {
                if (!currentUrl.startsWith("https://") && !currentUrl.startsWith("http://")) {
                    throw IllegalStateException("Blocked redirect to unsupported scheme.")
                }
                val conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 15_000
                    readTimeout = 30_000
                    requestMethod = "GET"
                    setRequestProperty("Accept", "application/vnd.android.package-archive, */*")
                }
                val code = conn.responseCode
                if (code in listOf(301, 302, 303, 307, 308)) {
                    val loc = conn.getHeaderField("Location").orEmpty().trim()
                    conn.disconnect()
                    if (loc.isEmpty() || ++redirects > 6) {
                        throw IllegalStateException("Too many redirects while downloading update.")
                    }
                    currentUrl = URL(URL(currentUrl), loc).toString()
                    continue
                }
                if (code !in 200..299) {
                    conn.disconnect()
                    throw IllegalStateException("Download failed with HTTP $code.")
                }
                connection = conn
                break
            }

            val totalBytes = connection!!.contentLengthLong
            val digest = MessageDigest.getInstance("SHA-256")
            var received = 0L
            var checkedMagic = false
            var lastEmitMs = 0L
            val buf = ByteArray(64 * 1024)
            connection.inputStream.use { input ->
                FileOutputStream(partFile).use { output ->
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        if (!checkedMagic && read >= 2) {
                            checkedMagic = true
                            if (buf[0] != 'P'.code.toByte() || buf[1] != 'K'.code.toByte()) {
                                throw IllegalStateException("Server did not return a valid APK archive.")
                            }
                        }
                        output.write(buf, 0, read)
                        digest.update(buf, 0, read)
                        received += read
                        val now = System.currentTimeMillis()
                        if (now - lastEmitMs >= 120L || (totalBytes > 0 && received >= totalBytes)) {
                            lastEmitMs = now
                            val snapReceived = received
                            val snapTotal = totalBytes
                            mainHandler.post {
                                appUpdateChannel?.invokeMethod(
                                    "onDownloadProgress",
                                    mapOf("received" to snapReceived, "total" to snapTotal)
                                )
                            }
                        }
                    }
                }
            }
            if (received == 0L) {
                throw IllegalStateException("Downloaded APK is empty.")
            }
            val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
            if (expectedSha.isNotEmpty() && actualSha != expectedSha) {
                partFile.delete()
                throw IllegalStateException("APK integrity verification failed (SHA-256 mismatch).")
            }
            if (targetFile.exists()) targetFile.delete()
            if (!partFile.renameTo(targetFile)) {
                partFile.copyTo(targetFile, overwrite = true)
                partFile.delete()
            }
            verifyApkPackageMatchesSelf(targetFile)

            if (autoInstall && canRequestInstalls()) {
                mainHandler.post { launchApkInstaller(targetFile) }
                return mapOf(
                    "status" to "installing",
                    "fileName" to fileName,
                    "sha256" to actualSha,
                    "bytes" to received
                )
            }
            return mapOf(
                "status" to if (autoInstall) "permission_required" else "downloaded",
                "fileName" to fileName,
                "sha256" to actualSha,
                "bytes" to received
            )
        } catch (e: Exception) {
            partFile.delete()
            throw e
        } finally {
            connection?.disconnect()
        }
    }

    private fun launchApkInstaller(apkFile: File) {
        val uri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            apkFile
        )
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }

    private fun configureLiveAudioChannel(flutterEngine: FlutterEngine) {
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_AUDIO_CHANNEL)
        liveAudioChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                    } else {
                        pendingPermissionResult?.success(false)
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            RECORD_AUDIO_REQUEST_CODE
                        )
                    }
                }

                "startCapture" -> result.success(startLiveCapture())
                "stopCapture" -> {
                    stopLiveCapture()
                    result.success(null)
                }

                "startPlayback" -> result.success(startLivePlayback())
                "playChunk" -> {
                    val data = call.argument<String>("data")
                    if (!data.isNullOrEmpty()) {
                        enqueueLivePlayback(data)
                    }
                    result.success(null)
                }
                "stopPlayback" -> {
                    stopLivePlayback()
                    result.success(null)
                }
                "flushPlayback" -> {
                    flushLivePlayback()
                    result.success(null)
                }
                "stopAll" -> {
                    stopLiveCapture()
                    stopLivePlayback()
                    stopLiveVideo()
                    restoreVoiceAudioMode()
                    setKeepScreenOn(false)
                    result.success(null)
                }

                "hasCameraPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.CAMERA
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                    } else {
                        pendingCameraPermissionResult?.success(false)
                        pendingCameraPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.CAMERA),
                            CAMERA_REQUEST_CODE
                        )
                    }
                }

                "startVideoCapture" -> {
                    result.success(startLiveVideo())
                }

                "stopVideoCapture" -> {
                    stopLiveVideo()
                    result.success(null)
                }

                "switchCamera" -> {
                    useFrontCamera = !useFrontCamera
                    if (liveVideoActive) {
                        stopLiveVideo()
                        result.success(startLiveVideo())
                    } else {
                        result.success(null)
                    }
                }

                "pickFile" -> {
                    val mimes = call.argument<List<String>>("mimeTypes")
                        ?.filter { it.isNotBlank() }
                        ?.toTypedArray()
                    launchFilePicker(result, mimes)
                }

                "shareText" -> {
                    val title = call.argument<String>("title") ?: "Wakil Document"
                    val text = call.argument<String>("text") ?: ""
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_SUBJECT, title)
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(intent, title))
                    result.success(true)
                }

                "printHtml" -> {
                    val title = (call.argument<String>("title") ?: "Wakil Document")
                        .replace(Regex("""[^\w\s\-]+"""), "")
                        .trim()
                        .ifEmpty { "Wakil Document" }
                    val html = call.argument<String>("html") ?: ""
                    runOnUiThread {
                        try {
                            val webView = WebView(this)
                            webView.webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(
                                    view: WebView?,
                                    request: WebResourceRequest?
                                ): Boolean = true

                                override fun onPageFinished(view: WebView?, url: String?) {
                                    val printManager =
                                        getSystemService(Context.PRINT_SERVICE) as? PrintManager
                                            ?: return
                                    val adapter = webView.createPrintDocumentAdapter(title)
                                    printManager.print(
                                        title,
                                        adapter,
                                        PrintAttributes.Builder().build()
                                    )
                                }
                            }
                            webView.loadDataWithBaseURL(null, html, "text/html", "UTF-8", null)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("print_failed", e.message, null)
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun startLiveCapture(): Boolean {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            return false
        }
        synchronized(liveCaptureThreadLock) {
            if (liveCapturing) {
                return true
            }
            val minBuffer = AudioRecord.getMinBufferSize(
                LIVE_INPUT_SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuffer <= 0) {
                return false
            }
            enterVoiceCommunicationMode()
            setKeepScreenOn(true)
            val record = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                    LIVE_INPUT_SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    maxOf(minBuffer * 2, LIVE_CHUNK_BYTES * 4)
                )
            } catch (e: Exception) {
                return false
            }
            if (record.state != AudioRecord.STATE_INITIALIZED) {
                record.release()
                return false
            }
            attachVoiceEffects(record.audioSessionId)
            liveRecord = record
            liveStopFlag.set(false)
            liveCapturing = true
            record.startRecording()
            val thread = Thread {
                val buffer = ByteArray(LIVE_CHUNK_BYTES)
                try {
                    while (liveCapturing && !Thread.currentThread().isInterrupted) {
                        val read = record.read(buffer, 0, buffer.size)
                        if (read <= 0) {
                            if (read == AudioRecord.ERROR_INVALID_OPERATION || read == AudioRecord.ERROR_BAD_VALUE) {
                                break
                            }
                            continue
                        }
                        val chunk = if (read == buffer.size) buffer else buffer.copyOf(read)
                        val encoded = Base64.encodeToString(chunk, Base64.NO_WRAP)
                        val level = computePcmLevel(chunk, read)
                        mainHandler.post {
                            liveAudioChannel?.invokeMethod(
                                "onAudioChunk",
                                mapOf("data" to encoded, "level" to level)
                            )
                        }
                    }
                } catch (_: Exception) {
                } finally {
                    try {
                        record.stop()
                    } catch (_: Exception) {
                    }
                    record.release()
                }
            }
            thread.isDaemon = true
            liveCaptureThread = thread
            thread.start()
            return true
        }
    }

    private fun computePcmLevel(buffer: ByteArray, length: Int): Double {
        var sumSquares = 0.0
        var samples = 0
        var i = 0
        while (i + 1 < length) {
            val sample = ((buffer[i + 1].toInt() shl 8) or (buffer[i].toInt() and 0xFF)).toShort()
            val normalized = sample / 32768.0
            sumSquares += normalized * normalized
            samples++
            i += 2
        }
        if (samples == 0) return 0.0
        val rms = sqrt(sumSquares / samples)
        // Voice levels are quiet in RMS terms; scale so speech reaches ~0.1-0.4.
        return (rms * 6.0).coerceIn(0.0, 1.0)
    }

    private fun enterVoiceCommunicationMode() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (savedAudioMode == null) {
                savedAudioMode = am.mode
                @Suppress("DEPRECATION")
                savedSpeakerphoneOn = am.isSpeakerphoneOn
            }
            am.mode = AudioManager.MODE_IN_COMMUNICATION
            routeToLoudspeaker(am)
        } catch (_: Exception) {
        }
    }

    private fun routeToLoudspeaker(am: AudioManager) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val speaker = am.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                }
                if (speaker != null) {
                    am.setCommunicationDevice(speaker)
                }
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = true
        } catch (_: Exception) {
        }
    }

    private fun restoreVoiceAudioMode() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                am.clearCommunicationDevice()
            }
            savedAudioMode?.let { am.mode = it }
            @Suppress("DEPRECATION")
            savedSpeakerphoneOn?.let { am.isSpeakerphoneOn = it }
        } catch (_: Exception) {
        } finally {
            savedAudioMode = null
            savedSpeakerphoneOn = null
        }
    }

    private fun attachVoiceEffects(sessionId: Int) {
        releaseVoiceEffects()
        try {
            if (AcousticEchoCanceler.isAvailable()) {
                echoCanceler = AcousticEchoCanceler.create(sessionId)?.apply {
                    enabled = true
                }
            }
        } catch (_: Exception) {
        }
        try {
            if (NoiseSuppressor.isAvailable()) {
                noiseSuppressor = NoiseSuppressor.create(sessionId)?.apply {
                    enabled = true
                }
            }
        } catch (_: Exception) {
        }
        try {
            if (AutomaticGainControl.isAvailable()) {
                gainControl = AutomaticGainControl.create(sessionId)?.apply {
                    enabled = true
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseVoiceEffects() {
        try { echoCanceler?.release() } catch (_: Exception) {}
        echoCanceler = null
        try { noiseSuppressor?.release() } catch (_: Exception) {}
        noiseSuppressor = null
        try { gainControl?.release() } catch (_: Exception) {}
        gainControl = null
    }

    private fun stopLiveCapture() {
        synchronized(liveCaptureThreadLock) {
            if (!liveCapturing) return
            liveCapturing = false
            liveStopFlag.set(true)
            try {
                liveRecord?.stop()
            } catch (_: Exception) {
            }
            val thread = liveCaptureThread
            liveCaptureThread = null
            liveRecord = null
            try {
                thread?.join(400)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
            releaseVoiceEffects()
        }
    }

    private fun setKeepScreenOn(enabled: Boolean) {
        mainHandler.post {
            try {
                if (enabled) {
                    window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun startLivePlayback(): Boolean {
        stopLivePlayback()
        enterVoiceCommunicationMode()
        setKeepScreenOn(true)
        val minBuffer = AudioTrack.getMinBufferSize(
            LIVE_OUTPUT_SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuffer <= 0) {
            return false
        }
        val track = try {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(LIVE_OUTPUT_SAMPLE_RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(maxOf(minBuffer * 2, 4096))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        } catch (_: Exception) {
            return false
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            return false
        }
        livePlaybackTrack = track
        livePlaying = true
        try {
            track.play()
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            routeToLoudspeaker(am)
        } catch (_: Exception) {
            livePlaying = false
            livePlaybackTrack = null
            track.release()
            return false
        }
        return true
    }

    private fun enqueueLivePlayback(base64Data: String) {
        if (!livePlaying) return
        val gen = playbackGeneration.get()
        livePlaybackExecutor.execute {
            if (!livePlaying || playbackGeneration.get() != gen) return@execute
            val track = livePlaybackTrack ?: return@execute
            try {
                val bytes = Base64.decode(base64Data, Base64.DEFAULT)
                var offset = 0
                while (offset < bytes.size && livePlaying && playbackGeneration.get() == gen) {
                    val written = track.write(bytes, offset, bytes.size - offset, AudioTrack.WRITE_BLOCKING)
                    if (written <= 0) break
                    offset += written
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun flushLivePlayback() {
        // Bump generation immediately so every queued chunk is dropped without blocking.
        playbackGeneration.incrementAndGet()
        val track = livePlaybackTrack ?: return
        try {
            track.pause()
            track.flush()
            if (livePlaying) {
                track.play()
            }
        } catch (_: Exception) {
        }
    }

    private fun stopLivePlayback() {
        playbackGeneration.incrementAndGet()
        livePlaying = false
        val track = livePlaybackTrack
        livePlaybackTrack = null
        livePlaybackExecutor.execute {
            val current = track ?: return@execute
            try {
                current.pause()
            } catch (_: Exception) {
            }
            try {
                current.flush()
            } catch (_: Exception) {
            }
            try {
                current.stop()
            } catch (_: Exception) {
            }
            current.release()
        }
    }

    private fun ensureRecognizer(): SpeechRecognizer? {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            return null
        }
        if (speechRecognizer == null) {
            speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this).apply {
                setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() {}

                    override fun onRmsChanged(rmsdB: Float) {
                        val normalized = ((rmsdB + 2f) / 12f).coerceIn(0f, 1f).toDouble()
                        speechChannel?.invokeMethod("onSoundLevel", mapOf("level" to normalized))
                    }

                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}

                    override fun onError(error: Int) {
                        speechChannel?.invokeMethod(
                            "onError",
                            mapOf(
                                "code" to mapSpeechErrorCode(error),
                                "message" to mapSpeechErrorMessage(error)
                            )
                        )
                    }

                    override fun onResults(results: Bundle?) {
                        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val scores = results?.getFloatArray(SpeechRecognizer.CONFIDENCE_SCORES)
                        val text = matches?.firstOrNull().orEmpty()
                        val confidence = scores?.firstOrNull()?.toDouble()
                        if (text.isNotBlank()) {
                            speechChannel?.invokeMethod(
                                "onTranscript",
                                mapOf(
                                    "text" to text,
                                    "isFinal" to true,
                                    "confidence" to confidence
                                )
                            )
                        }
                    }

                    override fun onPartialResults(partialResults: Bundle?) {
                        val matches =
                            partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val text = matches?.firstOrNull().orEmpty()
                        if (text.isNotBlank()) {
                            speechChannel?.invokeMethod(
                                "onTranscript",
                                mapOf(
                                    "text" to text,
                                    "isFinal" to false
                                )
                            )
                        }
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
            }
        }
        return speechRecognizer
    }

    private fun startSpeechRecognition(locale: String, result: MethodChannel.Result) {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            result.error("permission-denied", "Microphone permission is required.", null)
            return
        }

        val recognizer = ensureRecognizer()
        if (recognizer == null) {
            result.error("speech-unavailable", "Speech recognition service is unavailable.", null)
            return
        }

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, locale)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        recognizer.startListening(intent)
        result.success(null)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            RECORD_AUDIO_REQUEST_CODE -> {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                pendingPermissionResult?.success(granted)
                pendingPermissionResult = null
            }

            CAMERA_REQUEST_CODE -> {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                pendingCameraPermissionResult?.success(granted)
                pendingCameraPermissionResult = null
            }
        }
    }

    @Deprecated("Deprecated in AndroidX")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_FILE_REQUEST_CODE) {
            val pending = pendingFilePickResult
            pendingFilePickResult = null
            if (pending == null) return
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pending.success(null)
                return
            }
            readPickedFile(uri, pending)
        }
    }

    private fun launchFilePicker(
        result: MethodChannel.Result,
        mimeTypes: Array<String>? = null
    ) {
        pendingFilePickResult?.success(null)
        pendingFilePickResult = result
        try {
            val allowedMimes = if (mimeTypes != null && mimeTypes.isNotEmpty()) {
                mimeTypes
            } else {
                arrayOf("image/*", "video/*", "application/pdf", "text/*")
            }
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = if (allowedMimes.size == 1) allowedMimes[0] else "*/*"
                if (allowedMimes.size > 1) {
                    putExtra(Intent.EXTRA_MIME_TYPES, allowedMimes)
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK_FILE_REQUEST_CODE)
        } catch (e: Exception) {
            pendingFilePickResult = null
            result.error("picker-failed", e.message ?: "Unable to open file picker.", null)
        }
    }

    private fun readPickedFile(uri: Uri, result: MethodChannel.Result) {
        fileExecutor.execute {
            try {
                var displayName = "attachment"
                var fileSize = -1L
                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameIdx >= 0) {
                            displayName = cursor.getString(nameIdx) ?: displayName
                        }
                        val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                            fileSize = cursor.getLong(sizeIdx)
                        }
                    }
                }
                if (fileSize > MAX_PICKED_FILE_BYTES) {
                    mainHandler.post {
                        result.error(
                            "file-too-large",
                            "File exceeds 12 MB limit for live streaming.",
                            null
                        )
                    }
                    return@execute
                }
                val mimeType = contentResolver.getType(uri) ?: "application/octet-stream"
                val bytes = contentResolver.openInputStream(uri)?.use { stream ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val read = stream.read(buf)
                        if (read <= 0) break
                        total += read
                        if (total > MAX_PICKED_FILE_BYTES) {
                            mainHandler.post {
                                result.error(
                                    "file-too-large",
                                    "File exceeds 12 MB limit for live streaming.",
                                    null
                                )
                            }
                            return@execute
                        }
                        out.write(buf, 0, read)
                    }
                    out.toByteArray()
                }
                if (bytes == null || bytes.isEmpty()) {
                    mainHandler.post {
                        result.error("empty-file", "Selected file is empty.", null)
                    }
                    return@execute
                }
                val encoded = Base64.encodeToString(bytes, Base64.NO_WRAP)
                mainHandler.post {
                    result.success(
                        mapOf(
                            "name" to displayName,
                            "mimeType" to mimeType,
                            "size" to bytes.size,
                            "data" to encoded
                        )
                    )
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("read-failed", e.message ?: "Could not read selected file.", null)
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startLiveVideo(): Map<String, Any>? {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            return null
        }
        val engine = flutterEngine ?: return null
        if (liveVideoActive && previewSurfaceProducer != null) {
            return mapOf(
                "textureId" to previewSurfaceProducer!!.id(),
                "rotation" to previewDisplayRotation,
                "mirror" to previewShouldMirror,
                "front" to useFrontCamera,
                "width" to previewDisplayWidth,
                "height" to previewDisplayHeight
            )
        }
        return try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val desiredLens = if (useFrontCamera) {
                CameraCharacteristics.LENS_FACING_FRONT
            } else {
                CameraCharacteristics.LENS_FACING_BACK
            }
            var selectedId: String? = null
            var selectedChars: CameraCharacteristics? = null
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                if (chars.get(CameraCharacteristics.LENS_FACING) == desiredLens) {
                    selectedId = id
                    selectedChars = chars
                    cameraSensorOrientation =
                        chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
                    break
                }
            }
            val cameraId = selectedId ?: manager.cameraIdList.firstOrNull() ?: return null
            val chars = selectedChars ?: manager.getCameraCharacteristics(cameraId)
            if (cameraThread == null) {
                cameraThread = HandlerThread("WakilLiveCamera").apply { start() }
                cameraHandler = Handler(cameraThread!!.looper)
            }

            // Pick default crisp preview and lightweight live JPEG sizes dynamically from hardware.
            val displayMetrics = resources.displayMetrics
            val screenShort = minOf(displayMetrics.widthPixels, displayMetrics.heightPixels).coerceAtLeast(1)
            val screenLong = maxOf(displayMetrics.widthPixels, displayMetrics.heightPixels).coerceAtLeast(1)
            val targetLandscapeAspect = screenLong.toDouble() / screenShort.toDouble()

            val configMap = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val previewChoices = configMap?.getOutputSizes(SurfaceTexture::class.java)
            val previewSize = chooseOptimalSize(
                previewChoices,
                maxDimension = 1920,
                targetAspect = targetLandscapeAspect
            )
            val previewAspect = previewSize.width.toDouble() / previewSize.height.toDouble()
            val yuvChoices = configMap?.getOutputSizes(ImageFormat.YUV_420_888)
            val liveSize = chooseOptimalSize(
                yuvChoices,
                maxDimension = 960,
                targetAspect = previewAspect
            )

            val displayRotationDeg = getDisplayRotationDegrees()
            val uprightDeg = if (useFrontCamera) {
                (cameraSensorOrientation + displayRotationDeg) % 360
            } else {
                (cameraSensorOrientation - displayRotationDeg + 360) % 360
            }

            // Modern Flutter SurfaceProducer (handles Impeller Vulkan cleanly without legacy SurfaceTexture warnings).
            val producer = engine.renderer.createSurfaceProducer()
            producer.setSize(previewSize.width, previewSize.height)
            val pSurface = producer.surface
            previewSurfaceProducer = producer

            val handlesRotation = producer.handlesCropAndRotation()
            val previewRotation = if (handlesRotation) 0 else uprightDeg
            val shouldMirrorPreview = if (handlesRotation) false else useFrontCamera
            val uprightSwapped = (uprightDeg % 180) == 90
            val displayW = if (uprightSwapped) previewSize.height else previewSize.width
            val displayH = if (uprightSwapped) previewSize.width else previewSize.height

            previewDisplayWidth = displayW
            previewDisplayHeight = displayH
            previewDisplayRotation = previewRotation
            previewShouldMirror = shouldMirrorPreview

            Log.i(
                "WakilLiveCamera",
                "id=$cameraId front=$useFrontCamera sensor=$cameraSensorOrientation disp=$displayRotationDeg handles=$handlesRotation preview=${previewSize.width}x${previewSize.height} display=${displayW}x${displayH} rot=$previewRotation mirror=$shouldMirrorPreview live=${liveSize.width}x${liveSize.height}"
            )

            // Dedicated ImageReader strictly for throttled (~1 fps) JPEG frames to Gemini Live.
            val reader = ImageReader.newInstance(liveSize.width, liveSize.height, ImageFormat.YUV_420_888, 2)
            reader.setOnImageAvailableListener({ r ->
                val image = r.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    if (liveVideoActive && now - lastVideoFrameTimestampMs >= VIDEO_FRAME_INTERVAL_MS) {
                        lastVideoFrameTimestampMs = now
                        // Keep frames sent to Gemini un-mirrored so documents/text stay legible.
                        val jpeg = yuvImageToJpeg(image, uprightDeg, false)
                        if (jpeg != null) {
                            if (!loggedFirstVideoFrame) {
                                loggedFirstVideoFrame = true
                                Log.i("WakilLiveCamera", "First live JPEG sent bytes=${jpeg.size} rot=$uprightDeg")
                            }
                            val encoded = Base64.encodeToString(jpeg, Base64.NO_WRAP)
                            mainHandler.post {
                                liveAudioChannel?.invokeMethod(
                                    "onVideoFrame",
                                    mapOf("data" to encoded, "mimeType" to "image/jpeg")
                                )
                            }
                        }
                    }
                } catch (e: Exception) {
                    Log.w("WakilLiveCamera", "onVideoFrame failed: ${e.javaClass.simpleName}: ${e.message}")
                } finally {
                    image.close()
                }
            }, cameraHandler)
            imageReader = reader
            loggedFirstVideoFrame = false
            liveVideoActive = true
            lastVideoFrameTimestampMs = 0L

            val afModes = chars.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: IntArray(0)
            val aeModes = chars.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: IntArray(0)
            val awbModes = chars.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES) ?: IntArray(0)

            manager.openCamera(
                cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        if (!liveVideoActive) {
                            device.close()
                            return
                        }
                        cameraDevice = device
                        try {
                            val readerSurface = reader.surface
                            val req = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                addTarget(pSurface)
                                addTarget(readerSurface)
                                when {
                                    afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO) ->
                                        set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                                    afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) ->
                                        set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                                }
                                if (aeModes.contains(CaptureRequest.CONTROL_AE_MODE_ON)) {
                                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                                }
                                if (awbModes.contains(CaptureRequest.CONTROL_AWB_MODE_AUTO)) {
                                    set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
                                }
                            }
                            @Suppress("DEPRECATION")
                            device.createCaptureSession(
                                listOf(pSurface, readerSurface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        if (!liveVideoActive) {
                                            session.close()
                                            return
                                        }
                                        cameraCaptureSession = session
                                        try {
                                            session.setRepeatingRequest(req.build(), null, cameraHandler)
                                        } catch (_: Exception) {
                                        }
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        stopLiveVideo()
                                    }
                                },
                                cameraHandler
                            )
                        } catch (_: Exception) {
                            stopLiveVideo()
                        }
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        device.close()
                        cameraDevice = null
                        liveVideoActive = false
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        device.close()
                        cameraDevice = null
                        liveVideoActive = false
                    }
                },
                cameraHandler
            )
            mapOf(
                "textureId" to producer.id(),
                "rotation" to previewRotation,
                "mirror" to shouldMirrorPreview,
                "front" to useFrontCamera,
                "width" to displayW,
                "height" to displayH
            )
        } catch (_: Exception) {
            stopLiveVideo()
            null
        }
    }

    private fun getDisplayRotationDegrees(): Int {
        val rot = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.rotation ?: Surface.ROTATION_0
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.rotation
        }
        return when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
    }

    private fun chooseOptimalSize(
        choices: Array<Size>?,
        maxDimension: Int,
        targetAspect: Double
    ): Size {
        if (choices.isNullOrEmpty()) {
            return Size(640, 480)
        }
        val candidates = choices.filter { max(it.width, it.height) <= maxDimension }
            .ifEmpty { choices.toList() }
        // Prefer sizes closest to target aspect ratio, breaking ties by highest crisp resolution.
        val matching = candidates.filter {
            val aspect = it.width.toDouble() / it.height.toDouble()
            abs(aspect - targetAspect) <= 0.12
        }
        val pool = matching.ifEmpty { candidates }
        return pool.minWithOrNull(
            compareBy<Size>(
                { abs((it.width.toDouble() / it.height.toDouble()) - targetAspect) },
                { -(it.width.toLong() * it.height.toLong()) }
            )
        ) ?: Size(640, 480)
    }

    private fun stopLiveVideo() {
        liveVideoActive = false
        try {
            cameraCaptureSession?.close()
        } catch (_: Exception) {
        }
        cameraCaptureSession = null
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
            previewSurfaceProducer?.release()
        } catch (_: Exception) {
        }
        previewSurfaceProducer = null
        try {
            cameraThread?.quitSafely()
        } catch (_: Exception) {
        }
        cameraThread = null
        cameraHandler = null
    }

    private fun yuvImageToJpeg(image: Image, rotationDegrees: Int, mirror: Boolean): ByteArray? {
        val width = image.width
        val height = image.height
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]

        val nv21 = ByteArray(width * height + (width * height) / 2)
        val yBuf = yPlane.buffer
        val yRowStride = yPlane.rowStride
        val yPixelStride = yPlane.pixelStride
        var outIndex = 0
        val yLimit = yBuf.limit()
        for (row in 0 until height) {
            val rowStart = row * yRowStride
            for (col in 0 until width) {
                val idx = rowStart + col * yPixelStride
                nv21[outIndex++] = if (idx < yLimit) yBuf.get(idx) else 0
            }
        }
        val vBuf = vPlane.buffer
        val uBuf = uPlane.buffer
        val vLimit = vBuf.limit()
        val uLimit = uBuf.limit()
        val vRowStride = vPlane.rowStride
        val vPixelStride = vPlane.pixelStride
        val uRowStride = uPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        for (row in 0 until height / 2) {
            val vRowStart = row * vRowStride
            val uRowStart = row * uRowStride
            for (col in 0 until width / 2) {
                val vIdx = vRowStart + col * vPixelStride
                val uIdx = uRowStart + col * uPixelStride
                nv21[outIndex++] = if (vIdx < vLimit) vBuf.get(vIdx) else 128.toByte()
                nv21[outIndex++] = if (uIdx < uLimit) uBuf.get(uIdx) else 128.toByte()
            }
        }

        val yuv = YuvImage(nv21, ImageFormat.NV21, width, height, null)
        val rawOut = ByteArrayOutputStream()
        if (!yuv.compressToJpeg(Rect(0, 0, width, height), 72, rawOut)) {
            return null
        }
        val jpegBytes = rawOut.toByteArray()
        if (rotationDegrees == 0 && !mirror) {
            return jpegBytes
        }
        val bitmap = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return jpegBytes
        val matrix = Matrix()
        if (rotationDegrees != 0) {
            matrix.postRotate(rotationDegrees.toFloat())
        }
        if (mirror) {
            matrix.postScale(-1f, 1f)
        }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        val finalOut = ByteArrayOutputStream()
        rotated.compress(Bitmap.CompressFormat.JPEG, 70, finalOut)
        if (rotated != bitmap) {
            bitmap.recycle()
        }
        rotated.recycle()
        return finalOut.toByteArray()
    }

    private fun mapSpeechErrorCode(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission-denied"
        SpeechRecognizer.ERROR_NO_MATCH,
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "no-speech"
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network-error"
        SpeechRecognizer.ERROR_AUDIO -> "audio-error"
        else -> "speech-error"
    }

    private fun mapSpeechErrorMessage(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ->
            "Microphone permission is required for voice dictation."
        SpeechRecognizer.ERROR_NO_MATCH,
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT ->
            "No speech detected. Tap the mic to speak your legal query."
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT ->
            "Network unavailable for speech recognition."
        else -> "Speech recognition could not complete. Please try again."
    }

    private fun transportLabel(caps: NetworkCapabilities?): String = when {
        caps == null -> "none"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
        else -> "other"
    }

    private fun registerNetworkObserver(events: EventChannel.EventSink?) {
        unregisterNetworkObserver()
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        connectivityManager = cm
        val cb = object : ConnectivityManager.NetworkCallback() {
            private var lastTransport: String = transportLabel(cm.getNetworkCapabilities(cm.activeNetwork))

            private fun emit(eventType: String, transport: String) {
                mainHandler.post {
                    events?.success(mapOf("event" to eventType, "transport" to transport))
                }
            }

            override fun onAvailable(network: Network) {
                val t = transportLabel(cm.getNetworkCapabilities(network))
                lastTransport = t
                emit("available", t)
            }

            override fun onLost(network: Network) {
                lastTransport = "none"
                emit("lost", "none")
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                val t = transportLabel(networkCapabilities)
                if (t != lastTransport) {
                    lastTransport = t
                    emit("changed", t)
                }
            }
        }
        networkCallback = cb
        try {
            cm.registerDefaultNetworkCallback(cb)
        } catch (e: Exception) {
            Log.w("WakilNet", "registerDefaultNetworkCallback skipped: ${e.message}")
        }
    }

    private fun unregisterNetworkObserver() {
        val cm = connectivityManager
        val cb = networkCallback
        networkCallback = null
        if (cm != null && cb != null) {
            try {
                cm.unregisterNetworkCallback(cb)
            } catch (_: Exception) {
            }
        }
    }

    override fun onDestroy() {
        unregisterNetworkObserver()
        stopLiveCapture()
        stopLivePlayback()
        stopLiveVideo()
        restoreVoiceAudioMode()
        setKeepScreenOn(false)
        fileExecutor.shutdownNow()
        updateExecutor.shutdownNow()
        appUpdateChannel = null
        liveAudioChannel = null
        speechRecognizer?.destroy()
        speechRecognizer = null
        super.onDestroy()
    }
}
