package app.altriayu.jellume

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

internal const val SCRAPE_PERMISSION = 4217
private const val ONGOING = 0x5343414E
private const val RESULT = 0x53434152
private const val OPEN = "app.altriayu.jellume.SCRAPE_OPEN."
private const val DISMISS = "app.altriayu.jellume.SCRAPE_DISMISS."

// On Android 14+ the user can dismiss even an ongoing notice. Keep processing
// the job and posting its final result, without recreating the dismissed card.
class ScrapeDismissed : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action.startsWith(DISMISS)) ScrapeService.dismiss(action.removePrefix(DISMISS))
    }
}

private fun Context.notice(call: MethodCall, complete: Boolean): Notification {
    val id = requireNotNull(call.argument<String>("id"))
    val channel = if (complete) "scrape.results" else "scrape.progress"
    if (Build.VERSION.SDK_INT >= 26) {
        val importance = if (complete) NotificationManager.IMPORTANCE_DEFAULT else NotificationManager.IMPORTANCE_LOW
        getSystemService(NotificationManager::class.java)!!.createNotificationChannel(
            NotificationChannel(channel, call.argument<String>("channel")!!, importance)
        )
    }
    // Distinct actions keep taps independent even when two IDs hash alike.
    val open = Intent(this, MainActivity::class.java).apply {
        action = OPEN + id
        flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
    }
    val pending = PendingIntent.getActivity(this, 0, open,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    val builder = NotificationCompat.Builder(this, channel)
        .setSmallIcon(R.drawable.ic_scrape)
        .setContentIntent(pending)
        .setContentTitle(call.argument<String>("title"))
        .setContentText(call.argument<String>("body"))
        .setStyle(NotificationCompat.BigTextStyle().bigText(call.argument<String>("body")))
        .setOnlyAlertOnce(true)
        .setAutoCancel(complete)
        .setOngoing(!complete)
        .setShowWhen(complete)
        .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
    if (!complete) {
        val dismissed = Intent(this, ScrapeDismissed::class.java).apply {
            action = DISMISS + requireNotNull(call.argument<String>("run"))
        }
        builder.setDeleteIntent(PendingIntent.getBroadcast(this, 0, dismissed,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        val total = call.argument<Number>("total")!!.toInt().coerceAtLeast(0)
        val done = call.argument<Number>("done")!!.toInt().coerceIn(0, total)
        builder.setProgress(total, done, total == 0)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
    }
    return builder.build()
}

internal class ScrapeBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.altriayu.jellume/scrape")
    private val manager = activity.getSystemService(NotificationManager::class.java)!!
    private val alerts = ScrapeAlertQueue<Notification>()
    private var askOnFocus = false
    private var latest: Notification? = null
    private var dismissed = false
    private var ready = false
    private var pending: String? = null
    private var run: String? = null
    private var starting: MethodChannel.Result? = null
    private val handler = Handler(Looper.getMainLooper())
    private val deadline = Runnable { end(true) }

    init {
        open(activity.intent)
        channel.setMethodCallHandler(::handle)
    }

    fun open(intent: Intent?) {
        val action = intent?.action ?: return
        if (!action.startsWith(OPEN)) return
        intent.action = null
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val id = action.removePrefix(OPEN)
        if (!id.matches(Regex("[A-Za-z0-9_-]{1,128}"))) return
        if (ready) channel.invokeMethod("open", id) else pending = id
    }

    private fun allowed() = Build.VERSION.SDK_INT < 33 ||
        activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun onFocus() {
        if (askOnFocus && run != null) requestAlerts()
    }

    private fun requestAlerts() {
        askOnFocus = false
        if (Build.VERSION.SDK_INT < 33 || allowed() || alerts.requesting) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        // A dismissal leaves the permission unchanged. A denial may require
        // rationale, so do not keep prompting automatically on later jobs.
        if (activity.shouldShowRequestPermissionRationale(permission)) return
        if (!activity.hasWindowFocus()) {
            askOnFocus = true
            return
        }
        if (!alerts.beginRequest()) return
        try {
            activity.requestPermissions(arrayOf(permission), SCRAPE_PERMISSION)
        } catch (_: RuntimeException) {
            alerts.resolve(false, ::post)
        }
    }

    fun permissionResult(permissions: Array<out String>, results: IntArray) {
        val index = permissions.indexOf(Manifest.permission.POST_NOTIFICATIONS)
        val granted = results.getOrNull(index) == PackageManager.PERMISSION_GRANTED && allowed()
        alerts.resolve(granted, ::post)
        if (granted && run != null && starting == null && !dismissed) {
            latest?.let { runCatching { manager.notify(ONGOING, it) } }
        }
    }

    private fun post(id: String, notice: Notification) {
        runCatching { manager.notify(id, RESULT, notice) }
    }

    private fun clearResult(id: String) {
        alerts.clear(id)
        if (pending == id) pending = null
        runCatching { manager.cancel(id, RESULT) }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "initialize") {
            ready = true
            result.success(pending)
            pending = null
            return
        }
        val token = call.argument<String>("run")
        val id = requireNotNull(call.argument<String>("id"))
        when (call.method) {
            "begin" -> {
                end(false)
                dismissed = false
                run = requireNotNull(token)
                starting = result
                handler.postDelayed(deadline, 4500)
                clearResult(id)
                runCatching {
                    val notice = activity.notice(call, false)
                    latest = notice
                    ScrapeService.launch(activity, this, token, notice)
                }.onFailure { end(true) }
                requestAlerts()
                return
            }
            "progress" -> if (token != null && token == run && starting == null && !dismissed) {
                runCatching {
                    val notice = activity.notice(call, false)
                    latest = notice
                    if (allowed()) manager.notify(ONGOING, notice)
                }
            }
            "clear", "finish" -> {
                if (token != null && token == run) end(false)
                if (call.method == "clear") clearResult(id)
                else runCatching {
                    alerts.finish(id, activity.notice(call, true), allowed(), ::post)
                }
            }
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    fun started(token: String) {
        if (run != token) return
        handler.removeCallbacks(deadline)
        starting?.success(true)
        starting = null
    }

    fun dismiss(token: String) {
        if (run == token) dismissed = true
    }

    fun end(expired: Boolean) {
        val token = run ?: return
        run = null
        askOnFocus = false
        latest = null
        handler.removeCallbacks(deadline)
        ScrapeService.release(token)
        val waiting = starting
        starting = null
        waiting?.success(false)
        if (expired && waiting == null) channel.invokeMethod("expired", token)
    }

    fun dispose() {
        end(true)
        alerts.resolve(false, ::post)
        channel.setMethodCallHandler(null)
    }
}

// One serial queue, one live Dart engine. Keep the process foreground while
// its Activity is stopped, never restart a service without the owning engine.
class ScrapeService : Service() {
    private class Lease(val owner: WeakReference<ScrapeBridge>, val token: String, val notice: Notification)
    companion object {
        private var lease: Lease? = null
        private var service: ScrapeService? = null

        internal fun launch(context: Context, owner: ScrapeBridge, token: String, notice: Notification) {
            lease?.owner?.get()?.end(true)
            lease = Lease(WeakReference(owner), token, notice)
            val intent = Intent(context, ScrapeService::class.java).putExtra("run", token)
            checkNotNull(ContextCompat.startForegroundService(context, intent))
        }

        internal fun release(token: String) {
            if (lease?.token != token) return
            lease = null
            service?.shutdown()
        }

        internal fun dismiss(token: String) {
            if (lease?.token == token) lease?.owner?.get()?.dismiss(token)
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var active: Lease? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val job = lease
        val owner = job?.owner?.get()
        if (job == null || owner == null || job.token != intent?.getStringExtra("run")) {
            if (active == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        service = this
        active = job
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ONGOING, job.notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(ONGOING, job.notice)
            }
            wake = getSystemService(PowerManager::class.java)!!.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK, "Jellume:mediaScan")
            wake?.acquire(30 * 60 * 1000L)
            owner.started(job.token)
        } catch (_: RuntimeException) {
            owner.end(true)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) = expire()

    private fun expire() {
        val job = active
        if (job != null && lease === job) job.owner.get()?.end(true)
        if (active != null) {
            if (lease === job) lease = null
            shutdown()
        }
    }

    private fun shutdown() {
        active = null
        if (service === this) service = null
        if (wake?.isHeld == true) runCatching { wake?.release() }
        wake = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        expire()
        super.onDestroy()
    }
}
