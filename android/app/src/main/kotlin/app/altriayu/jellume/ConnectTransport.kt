package app.altriayu.jellume

internal class ConnectTransport(args: Map<*, *>) {
    val id = (args["playbackId"] as String).also { require(it.isNotBlank()) }
    val device = args["device"] as? String ?: ""
    val title = args["title"] as? String ?: ""
    val subtitle = args["subtitle"] as? String ?: ""
    val playing = args["playing"] == true
    val previous = args["hasPrevious"] == true
    val next = args["hasNext"] == true
    val duration = ((args["durationMs"] as? Number)?.toLong() ?: 0L).coerceAtLeast(0)
    val seekable = args["seekable"] == true && duration > 0
    val position = ((args["positionMs"] as? Number)?.toLong() ?: 0L)
        .coerceIn(0, duration.takeIf { it > 0 } ?: Long.MAX_VALUE)
    val speed = if (!playing) 0f else (args["rate"] as? Number)?.toFloat()
        ?.takeIf { it.isFinite() && it > 0 } ?: 1f

    fun command(action: String, target: Long? = null): Map<String, Any>? {
        val payload = mutableMapOf<String, Any>("playbackId" to id)
        val method = when (action) {
            "play", "pause" -> {
                payload["playing"] = action == "play"
                "setPlaying"
            }
            "seek" -> {
                if (!seekable || target == null) return null
                payload["positionMs"] = target.coerceIn(0, duration)
                action
            }
            "previous" -> if (previous) action else return null
            "next" -> if (next) action else return null
            else -> return null
        }
        return mapOf("action" to "playback.$method", "payload" to payload)
    }
}
