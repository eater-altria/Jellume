package app.altriayu.jellume

// Standalone JVM regression check. Compile with ScrapeAlertQueue.kt.
fun main() {
    val queue = ScrapeAlertQueue<String>()
    val posted = mutableListOf<String>()
    val post: (String, String) -> Unit = { id, text -> posted.add("$id/$text") }
    check(queue.beginRequest())
    check(!queue.beginRequest())
    queue.finish("short", "complete", false, post)
    queue.finish("deleted", "failed", false, post)
    queue.clear("deleted")
    queue.finish("short", "corrected", true, post)
    check(posted.isEmpty())
    queue.resolve(true, post)
    queue.resolve(true, post)
    check(posted == listOf("short/corrected"))

    check(queue.beginRequest())
    queue.finish("dismissed", "complete", false, post)
    queue.resolve(false, post)
    check(queue.beginRequest())
    queue.resolve(true, post)
    queue.finish("denied", "complete", false, post)
    queue.finish("allowed", "complete", true, post)
    check(posted == listOf("short/corrected", "allowed/complete"))
}
