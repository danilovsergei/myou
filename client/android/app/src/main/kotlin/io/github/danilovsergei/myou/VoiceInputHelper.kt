package io.github.danilovsergei.myou

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.speech.RecognizerIntent
import android.util.Log
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.sqrt

/**
 * Handles short voice-search audio capture (`AudioSource.VOICE_RECOGNITION`,
 * 16 kHz mono 16-bit PCM wrapped in WAV) and Android `RecognizerIntent` fallback.
 */
class VoiceInputHelper(private val activity: Activity) {
    companion object {
        const val CHANNEL_NAME = "myou/voice"
        private const val TAG = "VoiceInputHelper"

        private const val REQUEST_RECORD_AUDIO_CODE = 1002
        private const val REQUEST_SPEECH_FALLBACK_CODE = 1003

        private const val SAMPLE_RATE_HZ = 16000
        private const val CHANNEL_CONFIG = AudioFormat.CHANNEL_IN_MONO
        private const val AUDIO_FORMAT = AudioFormat.ENCODING_PCM_16BIT
        private const val READ_CHUNK_MS = 40

        private const val SPEECH_RMS_THRESHOLD = 450.0
        private const val MIN_SPEECH_DURATION_MS = 150L
        private const val END_SILENCE_MS = 1500L
        private const val INITIAL_SILENCE_MS = 6000L
        private const val MAX_RECORD_DURATION_MS = 15000L
        private const val LEVEL_INTERVAL_MS = 60L
        private const val CANCEL_JOIN_TIMEOUT_MS = 300L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val sessionSeq = AtomicInteger(0)
    private val stopRequested = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)

    private var channel: MethodChannel? = null
    private var recordingThread: Thread? = null
    @Volatile private var activeRecorder: AudioRecord? = null
    @Volatile private var voiceKeyEnabled = false
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingFallbackResult: MethodChannel.Result? = null

    fun attach(ch: MethodChannel) {
        channel = ch
        ch.setMethodCallHandler { call, result -> handleMethodCall(call, result) }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startRecording" -> handleStartRecording(result)
            "stopRecording" -> {
                stopRequested.set(true)
                result.success(null)
            }
            "cancelRecording" -> {
                cancelRequested.set(true)
                stopRequested.set(true)
                try {
                    activeRecorder?.stop()
                } catch (_: Throwable) {}
                pendingStartResult?.let {
                    pendingStartResult = null
                    it.success(null)
                }
                result.success(null)
            }
            "recognizeSpeechFallback" -> handleRecognizeSpeechFallback(result)
            "setVoiceKeyEnabled" -> {
                voiceKeyEnabled = call.argument<Boolean>("enabled") ?: false
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun handleVoiceKeyDown(keyCode: Int, repeatCount: Int): Boolean {
        val isVoiceKey = keyCode == KeyEvent.KEYCODE_SEARCH ||
            keyCode == KeyEvent.KEYCODE_VOICE_ASSIST ||
            keyCode == KeyEvent.KEYCODE_ASSIST
        if (!isVoiceKey || !voiceKeyEnabled) return false
        if (repeatCount == 0) {
            mainHandler.post {
                channel?.invokeMethod("onVoiceKeyPressed", keyCode)
            }
        }
        return true
    }

    private fun hasRecordAudioPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun handleStartRecording(result: MethodChannel.Result) {
        val prevThread = recordingThread
        if (prevThread?.isAlive == true) {
            if (cancelRequested.get()) {
                try {
                    prevThread.join(CANCEL_JOIN_TIMEOUT_MS)
                } catch (_: InterruptedException) {}
            }
            if (prevThread.isAlive) {
                result.error("AUDIO_RECORD_FAILED", "Recording is already in progress", null)
                return
            }
        }
        if (!hasRecordAudioPermission()) {
            if (pendingStartResult != null) {
                result.error("AUDIO_RECORD_FAILED", "Permission request already in progress", null)
                return
            }
            pendingStartResult = result
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO_CODE
            )
            return
        }
        beginRecording(result)
    }

    @SuppressLint("MissingPermission")
    private fun beginRecording(result: MethodChannel.Result) {
        if (!hasRecordAudioPermission()) {
            result.error("PERMISSION_DENIED", "Microphone permission denied", null)
            return
        }

        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE_HZ, CHANNEL_CONFIG, AUDIO_FORMAT)
        if (minBuf <= 0) {
            result.error("AUDIO_RECORD_FAILED", "AudioRecord unsupported on this device", null)
            return
        }
        val bufferSize = maxOf(minBuf * 2, SAMPLE_RATE_HZ / 5 * 2)

        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE_HZ,
                CHANNEL_CONFIG,
                AUDIO_FORMAT,
                bufferSize
            )
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to construct AudioRecord: ${e.message}")
            result.error("AUDIO_RECORD_FAILED", e.message ?: "Failed to open microphone", null)
            return
        }

        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            result.error("AUDIO_RECORD_FAILED", "AudioRecord failed to initialize", null)
            return
        }

        try {
            recorder.startRecording()
        } catch (e: Throwable) {
            recorder.release()
            result.error("AUDIO_RECORD_FAILED", e.message ?: "Failed to start recording", null)
            return
        }

        val sessionId = sessionSeq.incrementAndGet()
        stopRequested.set(false)
        cancelRequested.set(false)
        activeRecorder = recorder
        result.success(null)

        val thread = Thread({
            runCaptureLoop(recorder, sessionId)
        }, "myou-voice-capture")
        recordingThread = thread
        thread.start()
    }

    private fun runCaptureLoop(recorder: AudioRecord, sessionId: Int) {
        val pcmOut = ByteArrayOutputStream()
        val readBuf = ShortArray(SAMPLE_RATE_HZ * READ_CHUNK_MS / 1000)
        val byteBuf = ByteArray(readBuf.size * 2)

        val startMs = System.currentTimeMillis()
        var speechAccumMs = 0L
        var speechDetected = false
        var lastVoiceMs = startMs
        var lastLevelSentMs = 0L
        var failureCode: String? = null
        var failureMessage: String? = null

        try {
            while (!stopRequested.get() && !cancelRequested.get() && sessionId == sessionSeq.get()) {
                val samplesRead = recorder.read(readBuf, 0, readBuf.size)
                val nowMs = System.currentTimeMillis()

                if (samplesRead < 0) {
                    if (cancelRequested.get() || stopRequested.get()) break
                    failureCode = "AUDIO_RECORD_FAILED"
                    failureMessage = "AudioRecord read failed (code=$samplesRead)"
                    break
                }
                if (samplesRead == 0) {
                    if (nowMs - startMs >= MAX_RECORD_DURATION_MS) break
                    try {
                        Thread.sleep(10L)
                    } catch (_: InterruptedException) {
                        break
                    }
                    continue
                }
                val chunkDurationMs = (samplesRead * 1000L) / SAMPLE_RATE_HZ

                var sumSq = 0.0
                for (i in 0 until samplesRead) {
                    val s = readBuf[i]
                    sumSq += s.toDouble() * s.toDouble()
                    byteBuf[i * 2] = (s.toInt() and 0xFF).toByte()
                    byteBuf[i * 2 + 1] = ((s.toInt() shr 8) and 0xFF).toByte()
                }
                pcmOut.write(byteBuf, 0, samplesRead * 2)

                val rms = sqrt(sumSq / samplesRead)
                if (nowMs - lastLevelSentMs >= LEVEL_INTERVAL_MS) {
                    lastLevelSentMs = nowMs
                    val normalizedLevel = ((rms - 100.0) / 3500.0).coerceIn(0.0, 1.0)
                    mainHandler.post {
                        if (sessionId == sessionSeq.get() && !cancelRequested.get()) {
                            channel?.invokeMethod("onVoiceLevel", normalizedLevel)
                        }
                    }
                }

                if (rms >= SPEECH_RMS_THRESHOLD) {
                    lastVoiceMs = nowMs
                    if (!speechDetected) {
                        speechAccumMs += chunkDurationMs
                        if (speechAccumMs >= MIN_SPEECH_DURATION_MS) {
                            speechDetected = true
                        }
                    }
                } else if (!speechDetected) {
                    speechAccumMs = 0L
                }

                val totalMs = nowMs - startMs
                if (totalMs >= MAX_RECORD_DURATION_MS) {
                    break
                }
                if (speechDetected && nowMs - lastVoiceMs >= END_SILENCE_MS) {
                    break
                }
                if (!speechDetected && totalMs >= INITIAL_SILENCE_MS) {
                    break
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Voice capture error: ${e.message}")
            failureCode = "AUDIO_RECORD_FAILED"
            failureMessage = e.message ?: "Voice capture error"
        } finally {
            if (activeRecorder === recorder) {
                activeRecorder = null
            }
            try {
                recorder.stop()
            } catch (_: Throwable) {}
            try {
                recorder.release()
            } catch (_: Throwable) {}
        }

        if (cancelRequested.get() || sessionId != sessionSeq.get()) {
            return
        }

        if (failureCode != null) {
            val code = failureCode
            val msg = failureMessage ?: "Voice capture error"
            mainHandler.post {
                if (sessionId == sessionSeq.get() && !cancelRequested.get()) {
                    channel?.invokeMethod("onRecordingError", mapOf("code" to code, "message" to msg))
                }
            }
            return
        }

        val wavBytes = if (speechDetected || (stopRequested.get() && pcmOut.size() > 0)) {
            wrapPcmAsWav(pcmOut.toByteArray(), SAMPLE_RATE_HZ, 1, 16)
        } else {
            ByteArray(0)
        }
        mainHandler.post {
            if (sessionId == sessionSeq.get() && !cancelRequested.get()) {
                channel?.invokeMethod("onRecordingComplete", wavBytes)
            }
        }
    }

    private fun wrapPcmAsWav(
        pcmData: ByteArray,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int
    ): ByteArray {
        val byteRate = sampleRate * channels * bitsPerSample / 8
        val blockAlign = channels * bitsPerSample / 8
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + pcmData.size)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1.toShort()) // PCM
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort(blockAlign.toShort())
        header.putShort(bitsPerSample.toShort())
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(pcmData.size)

        val out = ByteArray(44 + pcmData.size)
        System.arraycopy(header.array(), 0, out, 0, 44)
        System.arraycopy(pcmData, 0, out, 44, pcmData.size)
        return out
    }

    private fun handleRecognizeSpeechFallback(result: MethodChannel.Result) {
        if (pendingFallbackResult != null) {
            result.error("SPEECH_BUSY", "Voice recognition is already active", null)
            return
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak to search YouTube")
        }
        try {
            pendingFallbackResult = result
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_SPEECH_FALLBACK_CODE)
        } catch (e: Exception) {
            pendingFallbackResult = null
            result.error("SPEECH_UNAVAILABLE", e.message ?: "Speech recognition unavailable", null)
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != REQUEST_RECORD_AUDIO_CODE) return false
        val pending = pendingStartResult ?: return true
        pendingStartResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (granted) {
            beginRecording(pending)
        } else {
            pending.error("PERMISSION_DENIED", "Microphone permission denied", null)
        }
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_SPEECH_FALLBACK_CODE) return false
        val pending = pendingFallbackResult ?: return true
        pendingFallbackResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.success("")
            return true
        }
        val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
        val best = matches?.firstOrNull()?.trim() ?: ""
        pending.success(best)
        return true
    }

    fun dispose() {
        voiceKeyEnabled = false
        cancelRequested.set(true)
        stopRequested.set(true)
        sessionSeq.incrementAndGet()
        try {
            activeRecorder?.stop()
        } catch (_: Throwable) {}
        pendingStartResult?.let {
            pendingStartResult = null
            it.error("CANCELLED", "Activity destroyed", null)
        }
        pendingFallbackResult?.let {
            pendingFallbackResult = null
            it.success("")
        }
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
