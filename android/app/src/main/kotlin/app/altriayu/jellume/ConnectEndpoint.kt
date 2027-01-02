package app.altriayu.jellume

import java.net.InetAddress

// Mirror network_policy.dart without its loopback exception. ULA addresses
// are routable without an interface zone, unlike link-local addresses.
internal fun InetAddress.connectLanAddress(): String? {
    val bytes = address
    val first = bytes[0].toInt() and 255
    val second = bytes[1].toInt() and 255
    val allowed = when (bytes.size) {
        4 -> first == 10 || first == 172 && second in 16..31 || first == 192 && second == 168
        16 -> first == 0xfc || first == 0xfd
        else -> false
    }
    return if (allowed) hostAddress?.substringBefore('%') else null
}

internal data class ConnectRecord(
    val id: String, val version: Int, val name: String, val addresses: List<String>, val port: Int,
) {
    fun event(candidates: List<String> = addresses): Map<String, Any> = mapOf(
        "id" to id, "version" to version, "name" to name, "address" to candidates.first(),
        "addresses" to candidates, "port" to port,
    )
}

// A device can be visible through several interfaces. Never combine records
// for different ports or protocol versions under one endpoint.
internal class ConnectRecords(private val emit: (String, Map<String, Any>) -> Unit) {
    private val records = linkedMapOf<String, ConnectRecord>()
    val size get() = records.size

    fun update(key: String, record: ConnectRecord?) {
        val before = records.remove(key)
        if (record != null) records[key] = record
        if (before != null && before.id != record?.id) publish(before.id)
        if (record != null) publish(record.id)
    }

    private fun publish(id: String) {
        val matching = records.values.filter { it.id == id }
        val latest = matching.lastOrNull()
        if (latest == null) {
            emit("lost", mapOf("id" to id))
            return
        }
        val candidates = matching.asReversed()
            .filter { it.port == latest.port && it.version == latest.version }
            .flatMap { it.addresses }.distinct()
        emit("found", latest.event(candidates))
    }
}

/** Untrusted discovery hints only. Authentication remains in the Dart session. */
internal fun connectEndpoint(
    txt: Map<String, ByteArray?>,
    addresses: List<InetAddress>,
    port: Int,
): ConnectRecord? {
    if (port !in 1..65535) return null
    fun field(key: String): String? = runCatching {
        txt[key]?.decodeToString(throwOnInvalidSequence = true)
    }.getOrNull()?.takeIf { it.isNotBlank() && it.none(Char::isISOControl) }

    val id = field("id")?.takeIf { it.length <= 192 } ?: return null
    val version = field("v")?.toIntOrNull()?.takeIf { it > 0 } ?: return null
    val name = field("name") ?: return null
    val candidates = addresses.mapNotNull { it.connectLanAddress() }.distinct()
    if (candidates.isEmpty()) return null
    return ConnectRecord(id, version, name, candidates, port)
}

// Compare stable network handles and address sets, ignoring initial callbacks,
// repeated link properties and address reordering after NSD registration.
internal class ConnectNetworks<N>(private var previous: Map<N, Set<String>>) {
    fun changed(snapshot: Map<N, Set<String>>): Boolean {
        if (snapshot == previous) return false
        previous = snapshot
        return true
    }
}
