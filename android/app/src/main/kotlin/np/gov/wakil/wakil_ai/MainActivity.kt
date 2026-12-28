package np.gov.wakil.wakil_ai

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val SPEECH_CHANNEL = "np.gov.wakil.wakil_ai/speech"
        private const val LIVE_AUDIO_CHANNEL = "np.gov.wakil.wakil_ai/live_audio"
        private const val RECORD_AUDIO_REQUEST_CODE = 4102

        // Gemini Live PCM formats: 16 kHz mono PCM16 up, 24 kHz mono PCM16 down.
        private const val LIVE_INPUT_SAMPLE_RATE = 16000
        private const val LIVE_OUTPUT_SAMPLE_RATE = 24000
        private const val LIVE_CHUNK_BYTES = 1280 // 40 ms @ 16 kHz PCM16 mono
    }

    private var speechChannel: MethodChannel? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    private var liveAudioChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val liveCaptureThreadLock = Any()
    @Volatile private var liveCapturing = false
    @Volatile private var livePlaying = false
    private var liveRecord: AudioRecord? = null
    private var livePlaybackTrack: AudioTrack? = null
    private var liveCaptureThread: Thread? = null
    private val livePlaybackExecutor = Executors.newSingleThreadExecutor()
    private val liveStopFlag = AtomicBoolean(false)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
                "stopAll" -> {
                    stopLiveCapture()
                    stopLivePlayback()
                    result.success(null)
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
            val record = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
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
        }
    }

    private fun startLivePlayback(): Boolean {
        stopLivePlayback()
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
                        .setUsage(AudioAttributes.USAGE_MEDIA)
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
                .setBufferSizeInBytes(maxOf(minBuffer * 4, 8192))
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
        livePlaybackExecutor.execute {
            val track = livePlaybackTrack ?: return@execute
            if (!livePlaying) return@execute
            try {
                val bytes = Base64.decode(base64Data, Base64.DEFAULT)
                var offset = 0
                while (offset < bytes.size && livePlaying) {
                    val written = track.write(bytes, offset, bytes.size - offset, AudioTrack.WRITE_BLOCKING)
                    if (written <= 0) break
                    offset += written
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun stopLivePlayback() {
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
        if (requestCode == RECORD_AUDIO_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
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

    override fun onDestroy() {
        stopLiveCapture()
        stopLivePlayback()
        liveAudioChannel = null
        speechRecognizer?.destroy()
        speechRecognizer = null
        super.onDestroy()
    }
}
