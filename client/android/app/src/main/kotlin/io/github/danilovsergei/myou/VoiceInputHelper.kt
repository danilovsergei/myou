package io.github.danilovsergei.myou

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
 * 16 kHz mono 16-bit PCM wrapped in WAV) for proxy-side Gemini transcription.
 */
class VoiceInputHelper(private val activity: Activity) {
    companion object {
        const val CHANNEL_NAME = "myou/voice"
        private const val TAG = "VoiceInputHelper"

        private const val REQUEST_RECORD_AUDIO_CODE = 1002

        private const val SAMPLE_RATE_HZ = 16000
        private const val CHANNEL_CONFIG = AudioFormat.CHANNEL_IN_MONO
        private const val AUDIO_FORMAT = AudioFormat.ENCODING_PCM_16BIT
        private const val READ_CHUNK_MS = 40

        private const val SPEECH_RMS_THRESHOLD = 450.0
        private const val MIN_SPEECH_DURATION_MS = 150L
        private const val END_SILENCE_MS = 1500L
        private const val INITIAL_SILENCE_MS = 6000L
        private const val MAX_RECORD_DURATION_MS = 15000L
        private const val MAX_PCM_BYTES = SAMPLE_RATE_HZ * 2 * (MAX_RECORD_DURATION_MS / 1000).toInt()
        private const val LEVEL_INTERVAL_MS = 60L
        private const val CANCEL_JOIN_TIMEOUT_MS = 300L
    }

    private fun invokeChannel(method: String, arguments: Any? = null) {
        try {
            channel?.invokeMethod(method, arguments)
        } catch (e: Exception) {
            Log.w(TAG, "invokeMethod($method) failed: ${e.message}")
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val sessionSeq = AtomicInteger(0)
    private val stopRequested = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)

    private val recorderLock = Any()
    private var channel: MethodChannel? = null
    @Volatile private var recordingThread: Thread? = null
    private var activeRecorder: AudioRecord? = null
    @Volatile private var voiceKeyEnabled = false
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingJoinResult: MethodChannel.Result? = null

    private fun cancelPendingJoin(reason: String) {
        pendingJoinResult?.let {
            pendingJoinResult = null
            it.error("CANCELLED", reason, null)
        }
    }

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
                sessionSeq.incrementAndGet()
                cancelPendingJoin("Recording cancelled")
                stopActiveRecorder()
                pendingStartResult?.let {
                    pendingStartResult = null
                    it.error("CANCELLED", "Recording cancelled", null)
                }
                result.success(null)
            }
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
                try {
                    channel?.invokeMethod("onVoiceKeyPressed", keyCode)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to emit voice key press: ${e.message}")
                }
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
        if (pendingJoinResult != null) {
            result.error("AUDIO_RECORD_FAILED", "Recording is already in progress", null)
            return
        }
        val prevThread = recordingThread
        if (prevThread?.isAlive == true) {
            if (cancelRequested.get()) {
                val seqAtWait = sessionSeq.get()
                pendingJoinResult = result
                try {
                    Thread({
                        try {
                            prevThread.join(CANCEL_JOIN_TIMEOUT_MS)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                        }
                        mainHandler.post {
                            if (pendingJoinResult !== result) return@post
                            pendingJoinResult = null
                            if (channel == null || sessionSeq.get() != seqAtWait) {
                                result.error("CANCELLED", "Recording cancelled", null)
                                return@post
                            }
                            if (prevThread.isAlive) {
                                result.error("AUDIO_RECORD_FAILED", "Recording is already in progress", null)
                                return@post
                            }
                            startAfterIdleCheck(result)
                        }
                    }, "myou-voice-join").start()
                } catch (e: Throwable) {
                    pendingJoinResult = null
                    result.error(
                        "AUDIO_RECORD_FAILED",
                        e.message ?: "Failed to start voice join thread",
                        null
                    )
                }
                return
            }
            result.error("AUDIO_RECORD_FAILED", "Recording is already in progress", null)
            return
        }
        startAfterIdleCheck(result)
    }

    private fun startAfterIdleCheck(result: MethodChannel.Result) {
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
        synchronized(recorderLock) {
            activeRecorder = recorder
        }

        lateinit var thread: Thread
        thread = Thread({
            try {
                runCaptureLoop(recorder, sessionId)
            } finally {
                if (recordingThread === thread) {
                    recordingThread = null
                }
            }
        }, "myou-voice-capture")
        recordingThread = thread
        try {
            thread.start()
        } catch (e: Throwable) {
            recordingThread = null
            synchronized(recorderLock) {
                if (activeRecorder === recorder) activeRecorder = null
            }
            try {
                recorder.release()
            } catch (_: Throwable) {
                // Recorder release during failed thread startup is best-effort.
            }
            result.error("AUDIO_RECORD_FAILED", e.message ?: "Failed to start capture thread", null)
            return
        }
        result.success(null)
    }

    private fun runCaptureLoop(recorder: AudioRecord, sessionId: Int) {
        val pcmOut = ByteArrayOutputStream()
        val readBuf = ShortArray(SAMPLE_RATE_HZ * READ_CHUNK_MS / 1000)
        val byteBuf = ByteArray(readBuf.size * 2)

        val startMs = SystemClock.elapsedRealtime()
        var speechAccumMs = 0L
        var speechDetected = false
        var lastVoiceMs = startMs
        var lastLevelSentMs = 0L
        var failureCode: String? = null
        var failureMessage: String? = null

        try {
            while (!stopRequested.get() && !cancelRequested.get() && sessionId == sessionSeq.get()) {
                val samplesRead = recorder.read(readBuf, 0, readBuf.size)
                val nowMs = SystemClock.elapsedRealtime()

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
                val remainingBytes = MAX_PCM_BYTES - pcmOut.size()
                if (remainingBytes <= 0) break
                val chunkBytes = (samplesRead * 2).coerceAtMost(remainingBytes)
                pcmOut.write(byteBuf, 0, chunkBytes)
                if (pcmOut.size() >= MAX_PCM_BYTES) break

                val rms = sqrt(sumSq / samplesRead)
                if (nowMs - lastLevelSentMs >= LEVEL_INTERVAL_MS) {
                    lastLevelSentMs = nowMs
                    val normalizedLevel = ((rms - 100.0) / 3500.0).coerceIn(0.0, 1.0)
                    mainHandler.post {
                        if (sessionId == sessionSeq.get() && !cancelRequested.get()) {
                            invokeChannel("onVoiceLevel", normalizedLevel)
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
            synchronized(recorderLock) {
                if (activeRecorder === recorder) {
                    activeRecorder = null
                }
                try {
                    recorder.stop()
                } catch (_: Exception) {
                    // Recorder may never have entered the recording state.
                }
                try {
                    recorder.release()
                } catch (_: Exception) {
                    // Recorder may already be released on teardown.
                }
            }
        }

        if (cancelRequested.get() || sessionId != sessionSeq.get()) {
            return
        }

        if (failureCode != null) {
            val code = failureCode
            val msg = failureMessage ?: "Voice capture error"
            mainHandler.post {
                if (sessionId == sessionSeq.get() && !cancelRequested.get()) {
                    invokeChannel("onRecordingError", mapOf("code" to code, "message" to msg))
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
                invokeChannel("onRecordingComplete", wavBytes)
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

    private fun stopActiveRecorder() {
        synchronized(recorderLock) {
            try {
                activeRecorder?.stop()
            } catch (_: Exception) {
                // Recorder may not have started or may already be stopped.
            }
        }
    }

    fun cancelForBackground() {
        if (pendingStartResult != null) return
        val hadPendingJoin = pendingJoinResult != null
        if (recordingThread?.isAlive == true || hadPendingJoin) {
            cancelRequested.set(true)
            stopRequested.set(true)
            val cancelledSeq = sessionSeq.incrementAndGet()
            cancelPendingJoin("Recording cancelled in background")
            stopActiveRecorder()
            if (!hadPendingJoin) {
                mainHandler.post {
                    if (sessionSeq.get() == cancelledSeq) {
                        invokeChannel(
                            "onRecordingError",
                            mapOf(
                                "code" to "CANCELLED",
                                "message" to "Recording cancelled in background"
                            )
                        )
                    }
                }
            }
        }
    }

    fun dispose() {
        voiceKeyEnabled = false
        cancelRequested.set(true)
        stopRequested.set(true)
        sessionSeq.incrementAndGet()
        recordingThread = null
        mainHandler.removeCallbacksAndMessages(null)
        stopActiveRecorder()
        cancelPendingJoin("Activity destroyed")
        pendingStartResult?.let {
            pendingStartResult = null
            it.error("CANCELLED", "Activity destroyed", null)
        }
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
