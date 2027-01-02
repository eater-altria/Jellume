@file:Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")

package app.altriayu.jellume

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.hardware.Camera
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.roundToInt

/** Camera1 keeps the offline scanner usable on legacy camera HALs. All camera
 * calls and luminance decoding are serialized off the Flutter/UI thread. */
class ConnectScanner : Activity(), SurfaceHolder.Callback {
    private val worker = HandlerThread("ConnectQr")
    private lateinit var handler: Handler
    private lateinit var preview: SurfaceView
    private lateinit var viewport: Viewport
    private lateinit var guide: Guide
    private val density get() = resources.displayMetrics.density
    private fun dp(value: Int) = (value * density).roundToInt()
    private val ink = 0xff0f1218.toInt()
    private var camera: Camera? = null // worker only
    private var resumed = false
    private var ready = false
    private var running = false
    @Volatile private var epoch = 0

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        worker.start()
        handler = Handler(worker.looper)
        title = getString(R.string.connect_scan_title)
        preview = SurfaceView(this).apply {
            setSecure(true)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        guide = Guide()
        viewport = Viewport().apply {
            addView(preview, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
            addView(guide)
        }
        preview.holder.addCallback(this)
        setContentView(scannerContent())
        if (!permitted() && state == null) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), 1)
        }
    }

    private fun scannerContent(): View {
        val config = resources.configuration
        val wide = config.screenWidthDp > config.screenHeightDp && config.screenWidthDp >= 480
        val root = LinearLayout(this).apply {
            orientation = if (wide) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
            setBackgroundColor(ink)
            if (Build.VERSION.SDK_INT >= 30) {
                window.setDecorFitsSystemWindows(false)
                setOnApplyWindowInsetsListener { view, insets ->
                    val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                    view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                    insets
                }
            } else fitsSystemWindows = true
        }
        val heading = label(R.string.connect_scan_title, 24, true).apply {
            gravity = Gravity.START
            setPadding(dp(22), dp(14), dp(16), dp(14))
            if (Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
        }
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setBackgroundColor(ink)
        }
        val hints = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            if (wide) addView(heading, LinearLayout.LayoutParams(-1, -2))
            addView(label(R.string.connect_scan_aim, 19, true))
            addView(label(R.string.connect_scan_network, 15, false))
            setPadding(0, dp(10), 0, dp(6))
        }
        val scroll = object : ScrollView(this) {
            override fun onMeasure(widthSpec: Int, heightSpec: Int) {
                val limit = MeasureSpec.getSize(heightSpec) / 3
                val capped = if (wide) heightSpec else MeasureSpec.makeMeasureSpec(
                    limit, MeasureSpec.AT_MOST,
                )
                super.onMeasure(widthSpec, capped)
            }
        }.apply { addView(hints) }
        if (wide) {
            root.addView(viewport, LinearLayout.LayoutParams(0, -1, 1.25f))
            root.addView(panel, LinearLayout.LayoutParams(0, -1, 1f))
            panel.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        } else {
            root.addView(heading, LinearLayout.LayoutParams(-1, -2))
            root.addView(viewport, LinearLayout.LayoutParams(-1, 0, 1f))
            root.addView(panel, LinearLayout.LayoutParams(-1, -2))
            panel.addView(scroll, LinearLayout.LayoutParams(-1, -2))
        }
        panel.addView(cancelButton(), LinearLayout.LayoutParams(-2, -2).apply {
            setMargins(dp(12), dp(8), dp(12), dp(16))
        })
        return root
    }

    private fun label(id: Int, size: Int, bold: Boolean) = TextView(this).apply {
        setText(id)
        textSize = size.toFloat()
        gravity = Gravity.CENTER
        maxWidth = dp(540)
        setPadding(dp(18), dp(4), dp(18), dp(4))
        setTextColor(if (bold) 0xfffafafb.toInt() else 0xffb5c1d1.toInt())
        if (bold) setTypeface(Typeface.DEFAULT, Typeface.BOLD)
    }

    private fun cancelButton() = Button(this).apply {
        setText(R.string.connect_scan_cancel)
        contentDescription = getString(R.string.connect_scan_cancel_description)
        setAllCaps(false)
        textSize = 17f
        minHeight = dp(52)
        minWidth = dp(168)
        setPadding(dp(24), dp(10), dp(24), dp(10))
        setTextColor(Color.WHITE)
        isFocusable = true
        fun pill(color: Int, outline: Boolean) = GradientDrawable().apply {
            cornerRadius = dp(60).toFloat()
            setColor(color)
            setStroke(dp(if (outline) 3 else 1), if (outline) Color.WHITE else 0xff526174.toInt())
        }
        backgroundTintList = null
        background = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), pill(0xff385381.toInt(), true))
            addState(intArrayOf(android.R.attr.state_focused), pill(0xff314765.toInt(), true))
            addState(intArrayOf(), pill(0xff242a35.toInt(), false))
        }
        setOnClickListener { finish() }
    }

    private inner class Viewport : FrameLayout(this@ConnectScanner) {
        var imageWidth = 0
        var imageHeight = 0

        override fun onMeasure(widthSpec: Int, heightSpec: Int) {
            super.onMeasure(widthSpec, heightSpec)
            val (w, h) = scannerPreview(measuredWidth, measuredHeight, imageWidth, imageHeight)
            preview.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
        }
    }

    private inner class Guide : View(this@ConnectScanner) {
        private val shade = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x990f1218.toInt() }
        private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = dp(4).toFloat()
            strokeCap = Paint.Cap.ROUND
        }
        private val mask = Path()
        private val corner = Path()
        var live = false
            set(value) {
                field = value
                invalidate()
            }

        override fun onSizeChanged(w: Int, h: Int, oldW: Int, oldH: Int) {
            val half = scannerSide(w, h, density) / 2
            val radius = minOf(dp(22).toFloat(), half / 4)
            val edge = radius * 2
            mask.reset()
            mask.fillType = Path.FillType.EVEN_ODD
            mask.addRect(-w.toFloat(), -h.toFloat(), w.toFloat(), h.toFloat(), Path.Direction.CW)
            mask.addRoundRect(-half, -half, half, half, radius, radius, Path.Direction.CW)
            corner.reset()
            corner.moveTo(-half, -half + edge)
            corner.lineTo(-half, -half + radius)
            corner.quadTo(-half, -half, -half + radius, -half)
            corner.lineTo(-half + edge, -half)
        }

        override fun onDraw(canvas: Canvas) {
            if (!live) canvas.drawColor(ink)
            canvas.save()
            canvas.translate(width / 2f, height / 2f)
            canvas.drawPath(mask, shade)
            repeat(4) {
                canvas.drawPath(corner, line)
                canvas.rotate(90f)
            }
            canvas.restore()
        }
    }

    private fun permitted() = checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (permitted()) start() else fail()
    }

    private fun fail() {
        if (!isFinishing) {
            setResult(RESULT_FIRST_USER)
            finish()
        }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        start()
    }

    override fun onPause() {
        resumed = false
        stop()
        super.onPause()
    }

    override fun onDestroy() {
        stop()
        worker.quitSafely()
        super.onDestroy()
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        ready = true
        start()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
    override fun surfaceDestroyed(holder: SurfaceHolder) {
        ready = false
        stop()
    }

    private fun stop() {
        guide.live = false
        running = false
        epoch++
        handler.post {
            camera?.let {
                runCatching { it.stopPreview() }
                runCatching { it.release() }
            }
            camera = null
        }
    }

    private fun start() {
        if (!ready || !resumed || running || !permitted() || isFinishing) return
        running = true
        val token = ++epoch
        val rotation = windowManager.defaultDisplay.rotation * 90
        val holder = preview.holder
        fun error() = runOnUiThread { if (epoch == token) fail() }
        handler.post {
            if (epoch != token) return@post
            try {
                val info = Camera.CameraInfo()
                val id = (0 until Camera.getNumberOfCameras()).firstOrNull {
                    Camera.getCameraInfo(it, info)
                    info.facing == Camera.CameraInfo.CAMERA_FACING_BACK
                } ?: 0
                Camera.getCameraInfo(id, info)
                val device = Camera.open(id)
                camera = device
                device.setErrorCallback { _, _ -> error() }
                val angle = if (info.facing == Camera.CameraInfo.CAMERA_FACING_FRONT)
                    (720 - info.orientation - rotation) % 360
                else (360 + info.orientation - rotation) % 360
                device.setDisplayOrientation(angle)
                val params = device.parameters
                val size = params.supportedPreviewSizes.minBy { kotlin.math.abs(it.width * it.height - 1280 * 720) }
                params.setPreviewSize(size.width, size.height)
                params.previewFormat = ImageFormat.NV21
                if (Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE in params.supportedFocusModes.orEmpty()) {
                    params.focusMode = Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE
                }
                device.parameters = params
                runOnUiThread {
                    if (epoch != token) return@runOnUiThread
                    viewport.imageWidth = if (angle % 180 == 0) size.width else size.height
                    viewport.imageHeight = if (angle % 180 == 0) size.height else size.width
                    viewport.requestLayout()
                }
                device.setPreviewDisplay(holder)
                device.startPreview()
                val callback = object : Camera.PreviewCallback {
                    private var firstFrame = true

                    override fun onPreviewFrame(frame: ByteArray?, source: Camera) {
                        if (epoch != token) return
                        if (firstFrame && frame != null) {
                            firstFrame = false
                            runOnUiThread { if (epoch == token && permitted()) guide.live = true }
                        }
                        val text = frame?.let { decodeConnectQr(it, size.width, size.height) }
                        if (text == null) {
                            handler.postDelayed({
                                if (epoch == token) runCatching { source.setOneShotPreviewCallback(this) }
                                    .onFailure { error() }
                            }, 90)
                        } else runOnUiThread {
                            if (epoch == token && !isFinishing) {
                                setResult(RESULT_OK, Intent().putExtra("qr", text))
                                finish()
                            }
                        }
                    }
                }
                device.setOneShotPreviewCallback(callback)
            } catch (_: Exception) {
                error()
            }
        }
    }
}
