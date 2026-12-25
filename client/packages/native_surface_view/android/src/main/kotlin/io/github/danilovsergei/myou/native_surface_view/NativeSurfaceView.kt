package io.github.danilovsergei.myou.native_surface_view

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec
import java.lang.reflect.Method
import java.util.concurrent.atomic.AtomicBoolean

class NativeSurfacePlatformView(
    context: Context,
    id: Int,
    creationParams: Map<String?, Any?>?,
    messenger: BinaryMessenger
) : PlatformView, SurfaceHolder.Callback {
    companion object {
        private const val TAG = "NativeSurfaceView"
        private const val RELEASE_GRACE_MS = 1500L

        @Volatile
        private var cachedHelperMethods: Pair<Method, Method>? = null

        private fun resolveHelperMethods(): Pair<Method, Method>? {
            cachedHelperMethods?.let { return it }
            return try {
                val helperClass =
                    Class.forName("com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper")
                val newRef = helperClass.getDeclaredMethod("newGlobalObjectRef", Any::class.java)
                    .apply { isAccessible = true }
                val delRef = helperClass.getDeclaredMethod(
                    "deleteGlobalObjectRef",
                    Long::class.javaPrimitiveType
                ).apply { isAccessible = true }
                Pair(newRef, delRef).also { cachedHelperMethods = it }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to resolve MediaKitAndroidHelper methods", e)
                null
            }
        }

        private fun deleteGlobalRef(ref: Long) {
            if (ref != 0L) {
                val delRef = resolveHelperMethods()?.second ?: return
                try {
                    delRef.invoke(null, ref)
                } catch (e: Exception) {
                    Log.e(TAG, "Failed to release native Surface wid", e)
                }
            }
        }
    }

    private val surfaceView = SurfaceView(context).apply {
        isFocusable = false
        isFocusableInTouchMode = false
        setZOrderMediaOverlay(true)
        holder.addCallback(this@NativeSurfacePlatformView)
    }
    private val channel = MethodChannel(messenger, "myou_native_surface_" + id)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var widRef: Long = 0

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getWid" -> {
                    Log.i(TAG, "getWid queried from Dart! Returning: " + widRef)
                    result.success(widRef)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = surfaceView

    override fun surfaceCreated(holder: SurfaceHolder) {
        val methods = resolveHelperMethods() ?: return
        val oldRef = widRef
        widRef = 0L
        if (oldRef != 0L) {
            scheduleDelayedRelease(oldRef)
        }
        val newRef = try {
            methods.first.invoke(null, holder.surface) as Long
        } catch (e: Exception) {
            Log.e(TAG, "Failed to obtain native Surface wid", e)
            return
        }
        widRef = newRef
        Log.i(TAG, "Native Surface created! widRef=" + widRef)
        try {
            channel.invokeMethod("onSurfaceCreated", mapOf("wid" to widRef))
        } catch (e: Exception) {
            Log.w(TAG, "Failed to notify onSurfaceCreated: ${e.message}")
            cleanupRef()
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        Log.i(TAG, "Surface changed: " + width + "x" + height)
        try {
            channel.invokeMethod("onSurfaceChanged", mapOf("width" to width, "height" to height))
        } catch (e: Exception) {
            Log.w(TAG, "Failed to notify onSurfaceChanged: ${e.message}")
        }
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        val refToRelease = widRef
        widRef = 0L
        Log.i(TAG, "Surface destroyed! widRef=" + refToRelease)
        if (refToRelease == 0L) {
            try {
                channel.invokeMethod("onSurfaceDestroyed", null)
            } catch (_: Exception) {
                // Flutter channel may already be detached during view teardown.
            }
            return
        }

        val releaseOnce = scheduleDelayedRelease(refToRelease, warnOnFallback = true)
        try {
            channel.invokeMethod("onSurfaceDestroyed", null, object : MethodChannel.Result {
                override fun success(result: Any?) = releaseOnce()
                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    Log.w(TAG, "onSurfaceDestroyed error ($errorCode: $errorMessage); keeping grace timer for widRef=$refToRelease")
                }
                override fun notImplemented() {
                    Log.w(TAG, "onSurfaceDestroyed not implemented; keeping grace timer for widRef=$refToRelease")
                }
            })
        } catch (_: Exception) {
            // Leave the already-scheduled 1500ms fallback timer armed so libmpv can finish detaching.
        }
    }

    private fun scheduleDelayedRelease(refToRelease: Long, warnOnFallback: Boolean = false): () -> Unit {
        val released = AtomicBoolean(false)
        lateinit var fallback: Runnable
        val releaseOnce: () -> Unit = {
            if (released.compareAndSet(false, true)) {
                mainHandler.removeCallbacks(fallback)
                deleteGlobalRef(refToRelease)
            }
        }
        fallback = Runnable {
            if (warnOnFallback && !released.get()) {
                Log.w(TAG, "Grace timeout releasing widRef=$refToRelease before Dart ack")
            }
            releaseOnce()
        }
        mainHandler.postDelayed(fallback, RELEASE_GRACE_MS)
        return releaseOnce
    }

    private fun cleanupRef() {
        val ref = widRef
        widRef = 0L
        deleteGlobalRef(ref)
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        // Keep already-scheduled 1500ms releases armed so libmpv can finish vo=null/wid=0 safely.
        val ref = widRef
        widRef = 0L
        if (ref != 0L) {
            scheduleDelayedRelease(ref)
        }
        surfaceView.holder.removeCallback(this)
    }
}

class NativeSurfaceViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val creationParams = args as? Map<String?, Any?>
        return NativeSurfacePlatformView(context, viewId, creationParams, messenger)
    }
}
