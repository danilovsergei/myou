package io.github.danilovsergei.myou

import android.Manifest
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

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
        private const val LINKS_CHANNEL = "myou/links"
        private const val REQUEST_NOTIFICATIONS_CODE = 1001
        private val uncaughtHandlerInstalled = AtomicBoolean(false)
        private const val MAX_CRASH_LOG_CHARS = 32 * 1024
        private const val MAX_EXIT_TRACE_BYTES = 8192

        fun installUncaughtExceptionHandler(appContext: Context) {
            if (!uncaughtHandlerInstalled.compareAndSet(false, true)) return
            val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                try {
                    val sw = StringWriter()
                    PrintWriter(sw).use { pw -> throwable.printStackTrace(pw) }
                    val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone("UTC")
                    }
                    val report = buildString {
                        appendLine("Timestamp: ${fmt.format(Date())}")
                        appendLine("Source: AndroidJVM")
                        appendLine("Thread: ${thread.name}")
                        appendLine("Exception: ${throwable.javaClass.name}: ${throwable.message ?: ""}")
                        appendLine("StackTrace:")
                        append(sw.toString())
                    }
                    val capped = if (report.length > MAX_CRASH_LOG_CHARS) {
                        report.substring(0, MAX_CRASH_LOG_CHARS) + "\n... [truncated]"
                    } else {
                        report
                    }
                    val crashFile = File(appContext.filesDir, "last_crash.log")
                    crashFile.parentFile?.mkdirs()
                    crashFile.writeText(capped, Charsets.UTF_8)
                } catch (_: Throwable) {
                    // Crash persistence must never mask the default uncaught exception handler.
                } finally {
                    previousHandler?.uncaughtException(thread, throwable)
                }
            }
        }

        private fun exitReasonName(reason: Int): String {
            return when (reason) {
                ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
                ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
                ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
                ApplicationExitInfo.REASON_CRASH -> "CRASH"
                ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
                ApplicationExitInfo.REASON_ANR -> "ANR"
                ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
                ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
                ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
                ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
                ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
                ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
                ApplicationExitInfo.REASON_OTHER -> "OTHER"
                ApplicationExitInfo.REASON_UNKNOWN -> "UNKNOWN"
                14 -> "FREEZER"
                15 -> "PACKAGE_STATE_CHANGE"
                16 -> "PACKAGE_UPDATED"
                else -> "REASON_$reason"
            }
        }
    }

    private var deviceChannel: MethodChannel? = null
    private var mediaChannel: MethodChannel? = null
    private var mediaCommandListener: ((String) -> Unit)? = null
    private var linksChannel: MethodChannel? = null
    private var voiceInputHelper: VoiceInputHelper? = null
    private var pendingIncomingLink: String? = null
    private var initialLinkConsumed = false
    private var requestedNotificationPermission = false
    private val exitReasonsExecutor = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        installUncaughtExceptionHandler(applicationContext)
        if (savedInstanceState == null &&
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0
        ) {
            pendingIncomingLink = extractIncomingLink(intent)
        }
        maybeRequestNotificationPermission()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val link = extractIncomingLink(intent) ?: return
        val ch = linksChannel
        if (initialLinkConsumed && ch != null) {
            try {
                ch.invokeMethod("onIncomingLink", link)
            } catch (e: Exception) {
                Log.w("MainActivity", "Failed to deliver incoming link: ${e.message}")
                pendingIncomingLink = link
            }
        } else {
            pendingIncomingLink = link
        }
    }

    private fun extractIncomingLink(intent: Intent?): String? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_VIEW -> intent.dataString?.trim()?.takeIf { it.isNotEmpty() }
            Intent.ACTION_SEND -> {
                if (intent.type?.startsWith("text/") == true) {
                    intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
                        ?.toString()
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }
                } else {
                    null
                }
            }
            else -> null
        }
    }

    private fun isAndroidTvDevice(): Boolean {
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        val isTvMode = uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        val hasLeanback = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return isTvMode || hasLeanback
    }

    private fun detectNetworkType(): String {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return "wifi"
            val active = cm.activeNetwork
            val caps = if (active != null) cm.getNetworkCapabilities(active) else null
            if (caps != null) {
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                ) {
                    return "wifi"
                }
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    return "cellular"
                }
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                    var hasValidatedWifi = false
                    var hasValidatedCellular = false
                    var hasUnvalidatedWifi = false
                    var hasUnvalidatedCellular = false

                    // Evaluate all underlying non-VPN networks because allNetworks order is unspecified.
                    for (network in cm.allNetworks) {
                        val netCaps = cm.getNetworkCapabilities(network) ?: continue
                        if (netCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                        if (!netCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
                        val validated = netCaps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                        val isWifiLike = netCaps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                            netCaps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                        val isCellular = netCaps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
                        if (isWifiLike) {
                            if (validated) hasValidatedWifi = true else hasUnvalidatedWifi = true
                        } else if (isCellular) {
                            if (validated) hasValidatedCellular = true else hasUnvalidatedCellular = true
                        }
                    }

                    return when {
                        hasValidatedWifi -> "wifi"
                        hasValidatedCellular -> "cellular"
                        cm.isActiveNetworkMetered -> "cellular"
                        hasUnvalidatedWifi -> "wifi"
                        hasUnvalidatedCellular -> "cellular"
                        else -> "wifi"
                    }
                }
            }
            "wifi"
        } catch (e: Throwable) {
            Log.w("MainActivity", "detectNetworkType failed; defaulting to wifi", e)
            "wifi"
        }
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

        deviceChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
        deviceChannel?.setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTv" -> result.success(isAndroidTvDevice())
                    "getNetworkType" -> result.success(detectNetworkType())
                    "getDeviceUpdateTarget" -> {
                        val primaryAbi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""
                        result.success(
                            mapOf(
                                "isTv" to isAndroidTvDevice(),
                                "abi" to primaryAbi
                            )
                        )
                    }
                    "getFilesDir" -> result.success(applicationContext.filesDir.absolutePath)
                    "getCacheDir" -> result.success(applicationContext.cacheDir.absolutePath)
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "openInstallSettings" -> openInstallPermissionSettings(result)
                    "installApk" -> handleInstallApk(call.argument<String>("filePath"), result)
                    "getHistoricalExitReasons" -> {
                        val maxCount = (call.argument<Number>("maxCount")?.toInt() ?: 5).coerceIn(1, 20)
                        handleHistoricalExitReasons(maxCount, result)
                    }
                    "shareText" -> handleShareText(
                        call.argument<String>("text"),
                        call.argument<String>("subject"),
                        result
                    )
                    "openUrl" -> handleOpenUrl(call.argument<String>("url"), result)
                    else -> result.notImplemented()
                }
            }

        val mediaCh = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL)
        mediaChannel = mediaCh
        val listener: (String) -> Unit = { command ->
            try {
                mediaCh.invokeMethod("onMediaCommand", command)
            } catch (e: Exception) {
                Log.w("MainActivity", "Failed to emit media command: ${e.message}")
            }
        }
        mediaCommandListener = listener
        MediaPlaybackService.setCommandListener(listener)

        mediaCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "startOrUpdate" -> {
                    val title = call.argument<String>("title") ?: "Myou"
                    val channel = call.argument<String>("channel") ?: "YouTube"
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                    if (MediaPlaybackService.isRunning) {
                        MediaPlaybackService.isStartPending = false
                    }
                    val wasStartPending = MediaPlaybackService.isStartPending
                    if (!isPlaying && !MediaPlaybackService.isRunning && !wasStartPending) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val startSeq = MediaPlaybackService.nextStartSeq()
                    val intent = Intent(this, MediaPlaybackService::class.java).apply {
                        action = MediaPlaybackService.ACTION_START_OR_UPDATE
                        putExtra(MediaPlaybackService.EXTRA_TITLE, title)
                        putExtra(MediaPlaybackService.EXTRA_CHANNEL, channel)
                        putExtra(MediaPlaybackService.EXTRA_IS_PLAYING, isPlaying)
                        putExtra(MediaPlaybackService.EXTRA_START_SEQ, startSeq)
                    }
                    try {
                        if (MediaPlaybackService.isRunning) {
                            startService(intent)
                        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            MediaPlaybackService.isStartPending = true
                            startForegroundService(intent)
                        } else {
                            MediaPlaybackService.isStartPending = true
                            startService(intent)
                        }
                        if (isPlaying) {
                            MediaPlaybackService.stopPendingOnStart = false
                        }
                    } catch (e: IllegalStateException) {
                        MediaPlaybackService.rollbackStartSeq(startSeq)
                        if (!wasStartPending) {
                            MediaPlaybackService.isStartPending = false
                        }
                        Log.w("MainActivity", "Foreground service start blocked: ${e.message}")
                        result.error("FOREGROUND_SERVICE_BLOCKED", e.message, null)
                        return@setMethodCallHandler
                    } catch (e: SecurityException) {
                        MediaPlaybackService.rollbackStartSeq(startSeq)
                        if (!wasStartPending) {
                            MediaPlaybackService.isStartPending = false
                        }
                        Log.w("MainActivity", "Foreground service start denied: ${e.message}")
                        result.error("FOREGROUND_SERVICE_BLOCKED", e.message, null)
                        return@setMethodCallHandler
                    }
                    result.success(null)
                }
                "stop" -> {
                    val stopIntent = Intent(this, MediaPlaybackService::class.java)
                    val stopTargetSeq = MediaPlaybackService.currentStartSeq()
                    if (MediaPlaybackService.isRunning) {
                        MediaPlaybackService.isRunning = false
                        MediaPlaybackService.isStartPending = false
                        MediaPlaybackService.stopPendingOnStart = false
                        stopService(stopIntent)
                    } else if (MediaPlaybackService.isStartPending) {
                        MediaPlaybackService.isStartPending = false
                        // Deliver ACTION_STOP_SILENT via startService so onStartCommand finishes any queued
                        // startForeground contract before stopping itself without emitting a stale stop command.
                        stopIntent.action = MediaPlaybackService.ACTION_STOP_SILENT
                        stopIntent.putExtra(MediaPlaybackService.EXTRA_START_SEQ, stopTargetSeq)
                        try {
                            startService(stopIntent)
                        } catch (e: IllegalStateException) {
                            MediaPlaybackService.stopPendingOnStart = true
                            Log.w("MainActivity", "Deferred service stop blocked: ${e.message}")
                        } catch (e: SecurityException) {
                            MediaPlaybackService.stopPendingOnStart = true
                            Log.w("MainActivity", "Deferred service stop denied: ${e.message}")
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        val linksCh = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LINKS_CHANNEL)
        linksChannel = linksCh
        linksCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeInitialLink" -> {
                    initialLinkConsumed = true
                    val link = pendingIncomingLink
                    pendingIncomingLink = null
                    result.success(link)
                }
                else -> result.notImplemented()
            }
        }

        val voiceCh = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VoiceInputHelper.CHANNEL_NAME)
        voiceInputHelper = VoiceInputHelper(this).also { it.attach(voiceCh) }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (voiceInputHelper?.onRequestPermissionsResult(requestCode, grantResults) == true) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun handleHistoricalExitReasons(maxCount: Int, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        val mainHandler = Handler(Looper.getMainLooper())
        try {
            exitReasonsExecutor.execute {
                val entries = mutableListOf<Map<String, Any?>>()
                try {
                    val am = applicationContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                    val reasons = am?.getHistoricalProcessExitReasons(
                        applicationContext.packageName,
                        0,
                        maxCount
                    ) ?: emptyList()
                    for (info in reasons) {
                        var traceSnippet = ""
                        if (info.reason == ApplicationExitInfo.REASON_ANR) {
                            try {
                                info.traceInputStream?.use { stream ->
                                    val buf = ByteArray(MAX_EXIT_TRACE_BYTES)
                                    var total = 0
                                    while (total < buf.size) {
                                        val n = stream.read(buf, total, buf.size - total)
                                        if (n <= 0) break
                                        total += n
                                    }
                                    if (total > 0) {
                                        traceSnippet = String(buf, 0, total, Charsets.UTF_8).trim()
                                    }
                                }
                            } catch (e: Throwable) {
                                Log.w("MainActivity", "Failed to read ANR exit trace: ${e.message}")
                            }
                        }
                        entries.add(
                            mapOf(
                                "timestampMs" to info.timestamp,
                                "pid" to info.pid,
                                "reasonCode" to info.reason,
                                "reason" to exitReasonName(info.reason),
                                "status" to info.status,
                                "importance" to info.importance,
                                "pssKb" to info.pss,
                                "rssKb" to info.rss,
                                "description" to (info.description ?: ""),
                                "traceSnippet" to traceSnippet
                            )
                        )
                    }
                } catch (e: Throwable) {
                    Log.w("MainActivity", "Failed to query historical exit reasons: ${e.message}")
                }
                mainHandler.post {
                    try {
                        result.success(if (isDestroyed || isFinishing) emptyList<Map<String, Any?>>() else entries)
                    } catch (_: IllegalStateException) {
                        // Reply already submitted or engine detached before background query finished.
                    }
                }
            }
        } catch (e: RejectedExecutionException) {
            Log.w("MainActivity", "Exit reasons executor shut down: ${e.message}")
            result.success(emptyList<Map<String, Any?>>())
        }
    }

    private fun launchUnknownSourcesSettings(result: MethodChannel.Result, successValue: Any) {
        try {
            val settingsIntent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                data = Uri.parse("package:${applicationContext.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(settingsIntent)
            result.success(successValue)
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to open unknown-sources settings: ${e.message}", e)
            result.error("PERMISSION_SETTINGS_FAILED", e.message, null)
        }
    }

    private fun openInstallPermissionSettings(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(true)
            return
        }
        launchUnknownSourcesSettings(result, true)
    }

    private fun handleInstallApk(filePath: String?, result: MethodChannel.Result) {
        if (filePath.isNullOrBlank()) {
            result.error("INVALID_PATH", "filePath is required", null)
            return
        }
        val file = File(filePath)
        val allowedRoot = File(filesDir, "updates").canonicalFile
        val canonicalFile = try {
            file.canonicalFile
        } catch (e: Exception) {
            result.error("INVALID_PATH", "Failed to resolve filePath: ${e.message}", null)
            return
        }
        val allowedPrefix = allowedRoot.path.trimEnd(File.separatorChar) + File.separator
        if (!canonicalFile.path.startsWith(allowedPrefix)) {
            result.error("INVALID_PATH", "APK path must reside inside app updates directory", null)
            return
        }
        if (!canonicalFile.exists() || !canonicalFile.isFile) {
            result.error("FILE_NOT_FOUND", "Update APK file does not exist", null)
            return
        }
        if (!canonicalFile.name.endsWith(".apk", ignoreCase = true)) {
            result.error("INVALID_PATH", "Update file must be an APK", null)
            return
        }

        val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }

        if (isFinishing || isDestroyed) {
            result.error("ACTIVITY_UNAVAILABLE", "Activity is finishing", null)
            return
        }

        if (!canInstall) {
            launchUnknownSourcesSettings(result, "NEEDS_PERMISSION")
            return
        }

        try {
            val contentUri = FileProvider.getUriForFile(
                this,
                "${applicationContext.packageName}.fileprovider",
                canonicalFile
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
            }
            startActivity(intent)
            result.success("INSTALLING")
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to launch package installer: ${e.message}", e)
            result.error("INSTALL_FAILED", e.message, null)
        }
    }

    private fun handleShareText(text: String?, subject: String?, result: MethodChannel.Result) {
        if (text.isNullOrBlank()) {
            result.error("INVALID_TEXT", "text is required", null)
            return
        }
        if (isFinishing || isDestroyed) {
            result.error("ACTIVITY_FINISHING", "activity is not active", null)
            return
        }
        try {
            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
                if (!subject.isNullOrBlank()) {
                    putExtra(Intent.EXTRA_SUBJECT, subject)
                    putExtra(Intent.EXTRA_TITLE, subject)
                }
            }
            startActivity(Intent.createChooser(sendIntent, null))
            result.success(true)
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to open share sheet: ${e.message}", e)
            result.error("SHARE_FAILED", e.message, null)
        }
    }

    private fun handleOpenUrl(url: String?, result: MethodChannel.Result) {
        val trimmed = url?.trim().orEmpty()
        if (trimmed.isEmpty()) {
            result.error("INVALID_URL", "url is required", null)
            return
        }
        if (isFinishing || isDestroyed) {
            result.error("ACTIVITY_FINISHING", "activity is not active", null)
            return
        }
        val uri = try {
            Uri.parse(trimmed).normalizeScheme()
        } catch (e: Exception) {
            result.error("UNSUPPORTED_URL", "Only http/https URLs with a host are supported", null)
            return
        }
        val scheme = uri.scheme
        val host = uri.host
        if (scheme !in setOf("http", "https") || host.isNullOrBlank() || host.all { it == '.' }) {
            result.error("UNSUPPORTED_URL", "Only http/https URLs with a host are supported", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
            }
            val resolved = packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            val resolvedPkg = resolved?.activityInfo?.packageName
            val candidates = if (resolvedPkg == packageName || resolvedPkg == "android") {
                packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            } else {
                emptyList()
            }
            val myouMatches = candidates.any { it.activityInfo.packageName == packageName }
            if (resolvedPkg == packageName || (resolvedPkg == "android" && myouMatches)) {
                val browserProbe = Intent(Intent.ACTION_VIEW, Uri.parse("$scheme://")).apply {
                    addCategory(Intent.CATEGORY_BROWSABLE)
                }
                val defaultBrowser =
                    packageManager.resolveActivity(browserProbe, PackageManager.MATCH_DEFAULT_ONLY)
                val targetActivity = if (defaultBrowser != null &&
                    defaultBrowser.activityInfo.packageName != packageName &&
                    defaultBrowser.activityInfo.packageName != "android"
                ) {
                    defaultBrowser.activityInfo
                } else {
                    candidates
                        .firstOrNull { it.activityInfo.packageName != packageName }
                        ?.activityInfo
                }
                if (targetActivity == null) {
                    result.error("NO_BROWSER", "No external browser available", null)
                    return
                }
                intent.setClassName(targetActivity.packageName, targetActivity.name)
            }
            startActivity(intent)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            Log.e("MainActivity", "No external browser available for host=$host", e)
            result.error("NO_BROWSER", "No external browser available", null)
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to open URL host=$host: ${e.message}", e)
            result.error("OPEN_URL_FAILED", e.message, null)
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (voiceInputHelper?.handleVoiceKeyDown(keyCode, event?.repeatCount ?: 0) == true) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onStop() {
        voiceInputHelper?.cancelForBackground()
        super.onStop()
    }

    override fun onDestroy() {
        MediaPlaybackService.clearCommandListenerIfMatches(mediaCommandListener)
        mediaCommandListener = null
        deviceChannel?.setMethodCallHandler(null)
        deviceChannel = null
        mediaChannel?.setMethodCallHandler(null)
        mediaChannel = null
        linksChannel?.setMethodCallHandler(null)
        linksChannel = null
        voiceInputHelper?.dispose()
        voiceInputHelper = null
        exitReasonsExecutor.shutdownNow()
        super.onDestroy()
    }
}
