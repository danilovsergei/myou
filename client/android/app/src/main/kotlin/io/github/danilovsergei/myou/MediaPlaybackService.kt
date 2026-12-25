package io.github.danilovsergei.myou

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import java.util.concurrent.atomic.AtomicLong

class MediaPlaybackService : Service() {
    companion object {
        private const val TAG = "MyouMediaService"
        private const val CHANNEL_ID = "myou_media_playback"
        private const val NOTIFICATION_ID = 4101

        const val ACTION_START_OR_UPDATE = "io.github.danilovsergei.myou.ACTION_START_OR_UPDATE"
        const val ACTION_TOGGLE = "io.github.danilovsergei.myou.ACTION_TOGGLE"
        const val ACTION_STOP = "io.github.danilovsergei.myou.ACTION_STOP"
        const val ACTION_STOP_SILENT = "io.github.danilovsergei.myou.ACTION_STOP_SILENT"

        const val EXTRA_TITLE = "title"
        const val EXTRA_CHANNEL = "channel"
        const val EXTRA_IS_PLAYING = "is_playing"
        const val EXTRA_START_SEQ = "start_seq"

        private val mainHandler = Handler(Looper.getMainLooper())
        private val latestStartSeq = AtomicLong(0L)

        fun nextStartSeq(): Long = latestStartSeq.incrementAndGet()
        fun currentStartSeq(): Long = latestStartSeq.get()
        fun rollbackStartSeq(seq: Long) {
            latestStartSeq.compareAndSet(seq, seq - 1L)
        }

        @Volatile
        var isRunning: Boolean = false
            internal set
        @Volatile
        var isStartPending: Boolean = false
        @Volatile
        var stopPendingOnStart: Boolean = false
        @Volatile
        private var commandListener: ((String) -> Unit)? = null

        fun setCommandListener(listener: ((String) -> Unit)?) {
            commandListener = listener
        }

        fun clearCommandListenerIfMatches(listener: ((String) -> Unit)?) {
            if (listener != null && commandListener === listener) {
                commandListener = null
            }
        }

        fun emitCommand(command: String) {
            mainHandler.post {
                commandListener?.invoke(command)
            }
        }
    }

    private var mediaSession: MediaSession? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus = false

    private var currentTitle: String = "Myou"
    private var currentChannel: String = "YouTube"
    private var currentIsPlaying: Boolean = false
    private var pausedByTransientFocusLoss: Boolean = false
    private var awaitingTransientPauseSync: Boolean = false
    private var lastHandledSeq: Long = 0L

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        if (Looper.myLooper() == Looper.getMainLooper()) {
            handleAudioFocusChange(focusChange)
        } else {
            mainHandler.post { handleAudioFocusChange(focusChange) }
        }
    }

    private fun handleAudioFocusChange(focusChange: Int) {
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                hasAudioFocus = false
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                emitCommand("pause")
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                hasAudioFocus = false
                if (currentIsPlaying) {
                    pausedByTransientFocusLoss = true
                    awaitingTransientPauseSync = true
                    emitCommand("pause")
                }
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
                awaitingTransientPauseSync = false
                if (pausedByTransientFocusLoss) {
                    pausedByTransientFocusLoss = false
                    emitCommand("play")
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager

        val session = MediaSession(this, "MyouMediaSession")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = emitCommand("play")
            override fun onPause() {
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                emitCommand("pause")
            }
            override fun onStop() {
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                emitCommand("stop")
                stopSelfCleanly()
            }
        })
        session.isActive = true
        mediaSession = session
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_TOGGLE -> {
                if (!isRunning) {
                    stopSelfCleanly(startId)
                    return START_NOT_STICKY
                }
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                emitCommand("toggle")
            }
            ACTION_STOP -> {
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                emitCommand("stop")
                stopSelfCleanly(startId)
            }
            ACTION_STOP_SILENT -> {
                val intentSeq = intent.getLongExtra(EXTRA_START_SEQ, 0L)
                if (intentSeq > 0L && intentSeq < latestStartSeq.get()) {
                    return START_NOT_STICKY
                }
                if (intentSeq > lastHandledSeq) lastHandledSeq = intentSeq
                isStartPending = false
                stopPendingOnStart = false
                pausedByTransientFocusLoss = false
                awaitingTransientPauseSync = false
                stopSelfCleanly(startId)
            }
            ACTION_START_OR_UPDATE, null -> {
                val intentSeq = intent?.getLongExtra(EXTRA_START_SEQ, 0L) ?: 0L
                if (intentSeq > lastHandledSeq) lastHandledSeq = intentSeq
                val isLatest = intentSeq == 0L || intentSeq >= latestStartSeq.get()
                isRunning = true
                if (isLatest) {
                    isStartPending = false
                }
                currentTitle = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: currentTitle
                currentChannel = intent?.getStringExtra(EXTRA_CHANNEL)?.takeIf { it.isNotBlank() } ?: currentChannel
                currentIsPlaying = intent?.getBooleanExtra(EXTRA_IS_PLAYING, currentIsPlaying) ?: currentIsPlaying
                val deferStop = stopPendingOnStart
                if (!deferStop) {
                    if (currentIsPlaying) {
                        pausedByTransientFocusLoss = false
                        awaitingTransientPauseSync = false
                        val granted = requestAudioFocus()
                        if (!granted) {
                            Log.w(TAG, "Audio focus denied; pausing playback")
                            currentIsPlaying = false
                            emitCommand("pause")
                        }
                    } else if (awaitingTransientPauseSync) {
                        // Consume the echoed pause state from AUDIOFOCUS_LOSS_TRANSIENT without losing auto-resume.
                        awaitingTransientPauseSync = false
                    } else {
                        pausedByTransientFocusLoss = false
                        abandonAudioFocus()
                    }
                    updatePlaybackState()
                    updateWakeLock(currentIsPlaying)
                }
                val notification = buildNotification()
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        startForeground(
                            NOTIFICATION_ID,
                            notification,
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                        )
                    } else {
                        startForeground(NOTIFICATION_ID, notification)
                    }
                    if (deferStop || stopPendingOnStart) {
                        stopPendingOnStart = false
                        stopSelfCleanly(startId)
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "startForeground failed: ${e.message}")
                    stopSelfCleanly(startId)
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        emitCommand("stop")
        stopSelfCleanly()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (lastHandledSeq >= latestStartSeq.get()) {
            isRunning = false
            isStartPending = false
            stopPendingOnStart = false
        }
        pausedByTransientFocusLoss = false
        awaitingTransientPauseSync = false
        releaseWakeLock()
        abandonAudioFocus()
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun stopSelfCleanly(startId: Int? = null) {
        if (lastHandledSeq >= latestStartSeq.get()) {
            isRunning = false
            isStartPending = false
            stopPendingOnStart = false
        }
        pausedByTransientFocusLoss = false
        awaitingTransientPauseSync = false
        releaseWakeLock()
        abandonAudioFocus()
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (startId != null) {
            stopSelf(startId)
        } else {
            stopSelf()
        }
    }

    private fun updatePlaybackState() {
        val session = mediaSession ?: return
        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, currentChannel)
            .build()
        session.setMetadata(metadata)

        val state = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_STOP
            )
            .setState(
                if (currentIsPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                PlaybackState.PLAYBACK_POSITION_UNKNOWN,
                if (currentIsPlaying) 1.0f else 0.0f
            )
            .build()
        session.setPlaybackState(state)
    }

    private fun buildNotification(): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val toggleIntent = Intent(this, MediaPlaybackService::class.java).apply {
            action = ACTION_TOGGLE
        }
        val togglePendingIntent = PendingIntent.getService(
            this,
            1,
            toggleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, MediaPlaybackService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPendingIntent = PendingIntent.getService(
            this,
            2,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val toggleIcon = if (currentIsPlaying) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.ic_media_play
        }
        val toggleLabel = if (currentIsPlaying) "Pause" else "Play"

        val toggleAction = Notification.Action.Builder(toggleIcon, toggleLabel, togglePendingIntent).build()
        val stopAction = Notification.Action.Builder(
            android.R.drawable.ic_menu_close_clear_cancel,
            "Stop",
            stopPendingIntent
        ).build()

        val style = Notification.MediaStyle()
            .setMediaSession(mediaSession?.sessionToken)
            .setShowActionsInCompactView(0, 1)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        return builder
            .setContentTitle(currentTitle)
            .setContentText(currentChannel)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentIntent(contentPendingIntent)
            .setOngoing(currentIsPlaying)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(toggleAction)
            .addAction(stopAction)
            .setStyle(style)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java) ?: return
            val existing = manager.getNotificationChannel(CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Background Audio Playback",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Controls audio playback when Myou is in the background"
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    private fun updateWakeLock(playing: Boolean) {
        if (playing) {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Myou:AudioWakeLock").apply {
                    setReferenceCounted(false)
                }
            }
            if (wakeLock?.isHeld == false) {
                try {
                    wakeLock?.acquire(4 * 60 * 60 * 1000L)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to acquire PARTIAL_WAKE_LOCK: ${e.message}")
                }
            }
        } else {
            releaseWakeLock()
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {
            // Wake lock may already be released by the system during service teardown.
        }
    }

    private fun requestAudioFocus(): Boolean {
        if (hasAudioFocus) return true
        val am = audioManager ?: return false
        val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { am.abandonAudioFocusRequest(it) }
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build()
                )
                .setOnAudioFocusChangeListener(audioFocusListener, mainHandler)
                .build()
            audioFocusRequest = req
            am.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            am.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN
            )
        }
        hasAudioFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasAudioFocus
    }

    private fun abandonAudioFocus() {
        val am = audioManager
        if (am != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                audioFocusRequest?.let { am.abandonAudioFocusRequest(it) }
            } else if (hasAudioFocus) {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(audioFocusListener)
            }
        }
        audioFocusRequest = null
        hasAudioFocus = false
    }
}
