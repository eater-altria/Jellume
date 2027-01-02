package app.altriayu.jellume

// Owned by the Activity on the main thread. Only the result of the current
// permission request may publish a deferred notification.
internal class ScrapeAlertQueue<T> {
    private val deferred = linkedMapOf<String, T>()
    var requesting = false
        private set

    fun beginRequest(): Boolean {
        if (requesting) return false
        requesting = true
        return true
    }

    fun finish(id: String, value: T, allowed: Boolean, publish: (String, T) -> Unit) {
        if (requesting) deferred[id] = value
        else if (allowed) publish(id, value)
    }

    fun clear(id: String) {
        deferred.remove(id)
    }

    fun resolve(granted: Boolean, publish: (String, T) -> Unit) {
        if (!requesting) return
        requesting = false
        val results = deferred.toMap()
        deferred.clear()
        if (granted) results.forEach { (id, item) -> publish(id, item) }
    }
}
