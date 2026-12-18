package io.github.danilovsergei.myou

import android.Manifest
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        init {
            val libs = listOf(
                "c++_shared",
                "avutil",
                "swscale",
                "swresample",
                "avcodec",
                "avformat",
                "avfilter",
                "avdevice",
                "mpv",
                "mediakitandroidhelper"
            )
            for (lib in libs) {
                try {
                    System.loadLibrary(lib)
                    Log.i("MainActivity", "Pre-loaded native library: lib$lib.so")
                } catch (e: Throwable) {
                    Log.w("MainActivity", "Pre-load lib$lib.so: ${e.message}")
                }
            }
        }

        private const val DEVICE_CHANNEL = "myou/device"
        private const val MEDIA_CHANNEL = "myou/media_service"
        private const val REQUEST_NOTIFICATIONS_CODE = 1001
    }

    private var mediaChannel: MethodChannel? = null
    private var requestedNotificationPermission = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        maybeRequestNotificationPermission()
    }

    private fun isAndroidTvDevice(): Boolean {
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        val isTvMode = uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        val hasLeanback = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return isTvMode || hasLeanback
    }

    private fun maybeRequestNotificationPermission() {
        if (requestedNotificationPermission || isAndroidTvDevice()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            requestedNotificationPermission = true
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATIONS_CODE
                )
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTv" -> result.success(isAndroidTvDevice())
                    else -> result.notImplemented()
                }
            }

        val mediaCh = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL)
        mediaChannel = mediaCh
        MediaPlaybackService.setCommandListener { command ->
            mediaCh.invokeMethod("onMediaCommand", command)
        }

        mediaCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "startOrUpdate" -> {
                    val title = call.argument<String>("title") ?: "Myou"
                    val channel = call.argument<String>("channel") ?: "YouTube"
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                    val intent = Intent(this, MediaPlaybackService::class.java).apply {
                        action = MediaPlaybackService.ACTION_START_OR_UPDATE
                        putExtra(MediaPlaybackService.EXTRA_TITLE, title)
                        putExtra(MediaPlaybackService.EXTRA_CHANNEL, channel)
                        putExtra(MediaPlaybackService.EXTRA_IS_PLAYING, isPlaying)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        startForegroundService(intent)
                    } else {
                        startService(intent)
                    }
                    result.success(null)
                }
                "stop" -> {
                    val intent = Intent(this, MediaPlaybackService::class.java).apply {
                        action = MediaPlaybackService.ACTION_STOP
                    }
                    stopService(intent)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        MediaPlaybackService.setCommandListener(null)
        mediaChannel?.setMethodCallHandler(null)
        mediaChannel = null
        super.onDestroy()
    }
}
