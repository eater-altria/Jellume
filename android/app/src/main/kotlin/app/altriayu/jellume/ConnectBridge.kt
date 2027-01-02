package app.altriayu.jellume

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class ConnectBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
    private val localPlayback: () -> Boolean,
) {
    companion object {
        const val SCAN = 0x4a51
    }

    private val channel = MethodChannel(messenger, "app.altriayu.jellume/connect")
    private val discovery = ConnectDiscovery(activity.applicationContext, channel)
    private val media = ConnectMedia(activity.applicationContext, channel, localPlayback)
    private var pending: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            try {
                when (call.method) {
                    "deviceName" -> return@setMethodCallHandler result.success(
                        runCatching {
                            Settings.Global.getString(activity.contentResolver, "device_name")
                        }.getOrNull()?.takeIf { it.isNotBlank() } ?: Build.MODEL,
                    )
                    "scan" -> {
                        if (activity.isTelevision()) return@setMethodCallHandler result.error("unsupported", null, null)
                        if (pending != null) return@setMethodCallHandler result.error("busy", null, null)
                        activity.startActivityForResult(Intent(activity, ConnectScanner::class.java), SCAN)
                        pending = result
                        return@setMethodCallHandler
                    }
                    "watchNetwork" -> discovery.watchNetwork(true)
                    "stopWatchingNetwork" -> discovery.watchNetwork(false)
                    "discover" -> discovery.start()
                    "stopDiscovery" -> discovery.stop()
                    "advertise" -> discovery.publish(args)
                    "stopAdvertising" -> discovery.unpublish()
                    "nowPlaying" -> if (activity.isTelevision() || localPlayback()) clearNowPlaying() else media.update(args)
                    "clearNowPlaying" -> clearNowPlaying()
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            } catch (_: Exception) {
                if (call.method == "nowPlaying") clearNowPlaying()
                result.error(if (call.method == "scan") "camera" else "unavailable", null, null)
            }
        }
    }

    fun scanResult(code: Int, data: Intent?) {
        val result = pending ?: return
        pending = null
        when (code) {
            Activity.RESULT_OK -> result.success(data?.getStringExtra("qr"))
            Activity.RESULT_CANCELED -> result.success(null)
            else -> result.error("camera", null, null)
        }
    }

    fun clearNowPlaying() = media.clear()

    fun dispose() {
        channel.setMethodCallHandler(null)
        scanResult(Activity.RESULT_CANCELED, null)
        discovery.watchNetwork(false)
        discovery.stop()
        discovery.unpublish()
        clearNowPlaying()
    }
}
