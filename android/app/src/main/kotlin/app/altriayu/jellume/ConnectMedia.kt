@file:Suppress("DEPRECATION")

package app.altriayu.jellume

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** Remote only. No audio focus, audio output, foreground service or volume emulation. */
internal class ConnectMedia(
    private val context: Context,
    private val channel: MethodChannel,
    private val localPlayback: () -> Boolean,
) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val channelId = "connect_remote"
    private val notificationId = 0x4a51
    private var current: Remote? = null

    init {
        // A process termination may have skipped the previous session's release.
        runCatching { manager?.cancel(notificationId) }
    }

    fun update(args: Map<*, *>) {
        val state = ConnectTransport(args)
        if (current?.state?.id != state.id || current?.state?.device != state.device) {
            clear()
            current = Remote(state)
        }
        current?.update(state)
    }

    fun clear() {
        val remote = current ?: return
        current = null
        remote.release()
    }

    private inner class Remote(var state: ConnectTransport) : MediaSession.Callback() {
        private val session = MediaSession(context, "Jellume Connect")
        private val intentAction = "${context.packageName}.connect.${UUID.randomUUID()}"
        private var registered = false
        private var displayed: ConnectTransport? = null
        private val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == intentAction) intent.getStringExtra("command")?.let { send(it) }
            }
        }

        private fun send(action: String, target: Long? = null) {
            if (current !== this || localPlayback()) return
            state.command(action, target)?.let { channel.invokeMethod("command", it) }
        }

        override fun onPlay() = send("play")
        override fun onPause() = send("pause")
        override fun onSkipToPrevious() = send("previous")
        override fun onSkipToNext() = send("next")
        override fun onSeekTo(pos: Long) = send("seek", pos)

        fun update(value: ConnectTransport) {
            state = value
            if (!session.isActive) {
                session.setCallback(this)
                session.setPlaybackToRemote(object : VolumeProvider(VOLUME_CONTROL_FIXED, 1, 1) {})
                session.setMediaButtonReceiver(null)
                session.isActive = true
            }
            var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE
            if (value.previous) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
            if (value.next) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
            if (value.seekable) actions = actions or PlaybackState.ACTION_SEEK_TO
            val status = if (value.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
            session.setPlaybackState(PlaybackState.Builder().setActions(actions)
                .setState(status, value.position, value.speed).build())
            val old = displayed
            val byline = listOf(value.device, value.subtitle).filter { it.isNotBlank() }.joinToString(" · ")
            if (old == null || old.title != value.title || old.subtitle != value.subtitle || old.duration != value.duration) {
                session.setMetadata(MediaMetadata.Builder()
                    .putString(MediaMetadata.METADATA_KEY_TITLE, value.title)
                    .putString(MediaMetadata.METADATA_KEY_ARTIST, byline)
                    .putLong(MediaMetadata.METADATA_KEY_DURATION, value.duration)
                    .build())
            } else if (old.playing == value.playing && old.previous == value.previous && old.next == value.next) return
            displayed = value
            runCatching { notifyControls(byline) }
        }

        private fun notifyControls(byline: String) {
            val notifications = manager ?: return
            if (!registered) {
                val filter = IntentFilter(intentAction)
                if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
                else context.registerReceiver(receiver, filter)
                registered = true
            }
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                notifications.createNotificationChannel(
                    NotificationChannel(channelId, "Jellume Connect", NotificationManager.IMPORTANCE_LOW),
                )
                Notification.Builder(context, channelId)
            } else Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            var count = 0
            fun add(command: String, label: Int, icon: Int) {
                val intent = Intent(intentAction).setPackage(context.packageName).putExtra("command", command)
                val pending = PendingIntent.getBroadcast(context, label, intent, PendingIntent.FLAG_IMMUTABLE)
                builder.addAction(icon, context.getString(label), pending)
                count++
            }
            if (state.previous) add("previous", R.string.connect_previous, android.R.drawable.ic_media_previous)
            if (state.playing) add("pause", R.string.connect_pause, android.R.drawable.ic_media_pause)
            else add("play", R.string.connect_play, android.R.drawable.ic_media_play)
            if (state.next) add("next", R.string.connect_next, android.R.drawable.ic_media_next)
            val style = Notification.MediaStyle().setMediaSession(session.sessionToken)
                .setShowActionsInCompactView(*IntArray(count) { it })
            val launch = Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            notifications.notify(notificationId, builder.setStyle(style)
                .setSmallIcon(R.drawable.ic_connect)
                .setContentIntent(PendingIntent.getActivity(context, notificationId, launch, PendingIntent.FLAG_IMMUTABLE))
                .setContentTitle(state.title).setContentText(byline)
                .setOnlyAlertOnce(true).setShowWhen(false)
                .setVisibility(Notification.VISIBILITY_PRIVATE).build())
        }

        fun release() {
            if (registered) runCatching { context.unregisterReceiver(receiver) }
            runCatching { manager?.cancel(notificationId) }
            runCatching { session.setCallback(null) }
            runCatching { session.release() }
        }
    }
}
