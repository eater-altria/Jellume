package app.altriayu.jellume

import android.app.Activity
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import android.view.SurfaceHolder
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterSurfaceView

/** EXPERIMENT: frame-rate request strategies, switched by debug.jellume.fps. */
class HighRefreshRate(private val activity: Activity) {
    private var mode = -1
    private var surfaceView: FlutterSurfaceView? = null
    private val handler = Handler(Looper.getMainLooper())
    private val poll = object : Runnable {
        override fun run() {
            val next = readMode()
            if (next != mode) {
                mode = next
                apply()
            }
            handler.postDelayed(this, 1000)
        }
    }
    private val callback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) = applySurface()
        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = applySurface()
        override fun surfaceDestroyed(holder: SurfaceHolder) {}
    }

    private fun readMode(): Int = try {
        val c = Class.forName("android.os.SystemProperties")
        (c.getMethod("get", String::class.java).invoke(null, "debug.jellume.fps") as String).toIntOrNull() ?: 0
    } catch (e: Throwable) { 0 }

    fun start() { handler.removeCallbacks(poll); handler.post(poll) }
    fun stop() {
        handler.removeCallbacks(poll)
        surfaceView?.holder?.removeCallback(callback)
        surfaceView = null
        mode = -1
    }

    private fun maxRate(): Pair<Int, Float>? {
        val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) activity.display else @Suppress("DEPRECATION") activity.windowManager.defaultDisplay
        display ?: return null
        val current = display.mode
        val best = display.supportedModes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .maxByOrNull { it.refreshRate } ?: return null
        return best.modeId to best.refreshRate
    }

    private fun find(view: View): FlutterSurfaceView? {
        if (view is FlutterSurfaceView) return view
        if (view is ViewGroup) for (i in 0 until view.childCount) find(view.getChildAt(i))?.let { return it }
        return null
    }

    fun apply() {
        val (id, rate) = maxRate() ?: return
        val attrs = activity.window.attributes
        attrs.preferredDisplayModeId = if (mode and 1 != 0) id else 0
        attrs.preferredRefreshRate = if (mode and 2 != 0) rate else 0f
        if (Build.VERSION.SDK_INT >= 35) attrs.setFrameRatePowerSavingsBalanced(mode and 8 == 0)
        activity.window.attributes = attrs
        val found = find(activity.window.decorView)
        if (found !== surfaceView) {
            surfaceView?.holder?.removeCallback(callback)
            surfaceView = found
            found?.holder?.addCallback(callback)
        }
        applySurface()
        Log.i("JellumeFps", "mode=$mode id=$id rate=$rate surface=${found != null}")
    }

    private fun applySurface() {
        val (_, rate) = maxRate() ?: return
        val surface = surfaceView?.holder?.surface ?: return
        if (!surface.isValid || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        try {
            if (mode and 4 != 0) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                    surface.setFrameRate(rate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT, Surface.CHANGE_FRAME_RATE_ALWAYS)
                else surface.setFrameRate(rate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            } else if (mode and 16 != 0 && Build.VERSION.SDK_INT >= 36) {
                surface.setFrameRate(rate, Surface.FRAME_RATE_COMPATIBILITY_AT_LEAST, Surface.CHANGE_FRAME_RATE_ALWAYS)
            } else {
                surface.setFrameRate(0f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            }
        } catch (e: Throwable) {
            Log.w("JellumeFps", "setFrameRate failed", e)
        }
    }
}
