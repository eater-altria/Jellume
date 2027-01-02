@file:Suppress("DEPRECATION")

package app.altriayu.jellume

import android.content.Context
import android.net.ConnectivityManager
import android.net.InetAddresses
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

internal enum class ConnectNsdFailure {
    DENIED, BUSY, OTHER;

    val event get() = mapOf("denied" to (this == DENIED))

    companion object {
        // NsdManager.FAILURE_PERMISSION_DENIED (API 37 / T Extension 22).
        // Use the published callback value so older compile SDKs also build.
        private const val PERMISSION_DENIED = 7

        fun from(code: Int) = when (code) {
            PERMISSION_DENIED -> DENIED
            NsdManager.FAILURE_ALREADY_ACTIVE -> BUSY
            else -> OTHER
        }

        // Only classify exceptions caught at an NSD operation, never camera,
        // notification, connectivity-monitor or unrelated platform errors.
        fun from(cause: Exception) = if (cause is SecurityException) DENIED else OTHER
    }
}

internal class ConnectDiscovery(context: Context, private val channel: MethodChannel) {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val type = "_jellume._tcp."
    private var browser: Browser? = null
    private var publisher: Publisher? = null
    private var monitor: Monitor? = null
    private var watching = false

    fun watchNetwork(enabled: Boolean) {
        watching = enabled
        watch()
    }

    private fun event(name: String) = channel.invokeMethod(name, emptyMap<String, Any>())

    private fun discoveryFailed(failure: ConnectNsdFailure) =
        channel.invokeMethod("discoveryFailed", failure.event)

    private fun lan(includeVpn: Boolean = true) =
        connectivity?.allNetworks.orEmpty().filter { network ->
            connectivity?.getNetworkCapabilities(network)?.let {
                // A VPN may also report its underlying Wi-Fi transport.
                if (it.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) includeVpn
                else it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    it.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            } == true
        }.associateWith { network ->
            connectivity?.getLinkProperties(network)?.linkAddresses.orEmpty()
                .mapNotNull { it.address.connectLanAddress() }.toSet()
        }

    private inner class Monitor : ConnectivityManager.NetworkCallback() {
        private val networks = ConnectNetworks(lan())
        private val check = Runnable {
            if (monitor === this) runCatching { lan() }.onSuccess {
                if (networks.changed(it)) {
                    event("networkChanged")
                    // Dart clears discovered routes on a path change. Browse
                    // again even if an unchanged service won't emit a new add.
                    if (browser != null) {
                        stop()
                        runCatching { start() }.onFailure { discoveryFailed(ConnectNsdFailure.OTHER) }
                    }
                }
            }
        }

        fun changed() {
            main.removeCallbacks(check)
            main.postDelayed(check, 350)
        }

        fun cancel() = main.removeCallbacks(check)

        override fun onAvailable(network: Network) = changed()
        override fun onLost(network: Network) = changed()
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = changed()
    }

    private fun request(includeVpn: Boolean = false) = NetworkRequest.Builder()
        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
        .apply {
            if (includeVpn) {
                addTransportType(NetworkCapabilities.TRANSPORT_VPN)
                removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            }
        }
        .build()

    private fun watch() {
        if (!watching && browser == null && publisher == null) {
            monitor?.let {
                it.cancel()
                runCatching { connectivity?.unregisterNetworkCallback(it) }
            }
            monitor = null
        } else if (monitor == null) runCatching {
            val listener = Monitor()
            checkNotNull(connectivity).registerNetworkCallback(request(includeVpn = true), listener)
            monitor = listener
            listener.changed()
        }
    }

    private inner class Publisher(
        val args: Map<*, *>,
        val networks: Map<Network, Set<String>>,
    ) : NsdManager.RegistrationListener {
        override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) {
            main.post {
                if (publisher === this) {
                    publisher = null
                    watch()
                    discoveryFailed(ConnectNsdFailure.from(code))
                }
            }
        }

        override fun onServiceRegistered(info: NsdServiceInfo) {
            main.post { if (publisher !== this) runCatching { nsd?.unregisterService(this) } }
        }

        override fun onServiceUnregistered(info: NsdServiceInfo) = Unit
        override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) = Unit
    }

    fun publish(args: Map<*, *>) {
        val networks = lan(includeVpn = false)
        if (publisher?.let { it.args == args && it.networks == networks } == true) return
        unpublish()
        val id = args["id"] as String
        val name = args["name"] as String
        val info = NsdServiceInfo().apply {
            serviceType = type
            serviceName = "Jellume-" + id.take(24)
            port = (args["port"] as Number).toInt()
            setAttribute("id", id)
            setAttribute("name", name)
            setAttribute("v", "1")
            if (Build.VERSION.SDK_INT >= 33) {
                val target = InetAddresses.parseNumericAddress(args["address"] as String).connectLanAddress()
                network = networks.entries.first { target in it.value }.key
            }
        }
        val listener = Publisher(args, networks)
        try {
            checkNotNull(nsd).registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (error: SecurityException) {
            return discoveryFailed(ConnectNsdFailure.from(error))
        }
        publisher = listener
        watch()
    }

    fun unpublish() {
        publisher?.let { runCatching { nsd?.unregisterService(it) } }
        publisher = null
        watch()
    }

    fun start() {
        if (browser != null) return
        val listener = Browser()
        val manager = checkNotNull(nsd)
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                manager.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, request(), { main.post(it) }, listener)
            } else {
                manager.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, listener)
            }
        } catch (error: SecurityException) {
            return discoveryFailed(ConnectNsdFailure.from(error))
        }
        browser = listener
        watch()
    }

    fun stop() {
        browser?.let {
            it.cancelResolution()
            runCatching { nsd?.stopServiceDiscovery(it) }
        }
        browser = null
        watch()
    }

    // Older NSD stacks accept only one outstanding resolution per client.
    private inner class Browser : NsdManager.DiscoveryListener {
        private val pending = linkedMapOf<String, NsdServiceInfo>()
        private val known = ConnectRecords { method, data -> channel.invokeMethod(method, data) }
        private var resolving: NsdServiceInfo? = null
        private var listener: NsdManager.ResolveListener? = null
        private var retries = 0
        private var retry: Runnable? = null
        private val timeout = Runnable {
            if (browser === this) {
                val info = resolving ?: return@Runnable
                val key = key(info)
                // One stale service must not erase other validated results.
                if (pending[key] === info) pending.remove(key)
                cancelResolution()
                retries = 0
                next()
            }
        }

        fun cancelResolution() {
            main.removeCallbacks(timeout)
            retry?.let { main.removeCallbacks(it) }
            retry = null
            if (Build.VERSION.SDK_INT >= 34) {
                listener?.let { runCatching { nsd?.stopServiceResolution(it) } }
            }
            listener = null
            resolving = null
        }

        private fun post(block: () -> Unit) {
            main.post { if (browser === this) block() }
        }

        private fun key(info: NsdServiceInfo) =
            if (Build.VERSION.SDK_INT >= 33) "${info.network}/${info.serviceName}" else info.serviceName

        override fun onServiceFound(info: NsdServiceInfo) = post {
            if (info.serviceType.trim('.') != type.trim('.') || pending.size + known.size >= 64) return@post
            pending[key(info)] = info
            next()
        }

        override fun onServiceLost(info: NsdServiceInfo) = post {
            val lostKey = key(info)
            pending.remove(lostKey)
            known.update(lostKey, null)
            if (resolving?.let { key(it) } == lostKey) {
                cancelResolution()
                retries = 0
                next()
            }
        }

        private fun next() {
            if (resolving != null) return
            val info = pending.values.firstOrNull() ?: return
            resolving = info
            main.postDelayed(timeout, 12000)
            fun finish(result: NsdServiceInfo?, failure: ConnectNsdFailure? = null) = post {
                if (resolving !== info) return@post
                main.removeCallbacks(timeout)
                listener = null
                if (failure == ConnectNsdFailure.DENIED) {
                    fail(failure)
                    return@post
                }
                if (failure == ConnectNsdFailure.BUSY && retries < 3) {
                    // A pre-34 resolver can outlive a stopped discovery.
                    val task = Runnable {
                        if (browser === this && resolving === info) {
                            retry = null
                            resolving = null
                            next()
                        }
                    }
                    retry = task
                    main.postDelayed(task, 300L shl retries++)
                    return@post
                }
                retries = 0
                resolving = null
                val key = key(info)
                if (pending[key] === info) {
                    pending.remove(key)
                    if (result != null) report(key, result)
                }
                next()
            }
            try {
                val resolver = object : NsdManager.ResolveListener {
                    override fun onServiceResolved(service: NsdServiceInfo) = finish(service)
                    override fun onResolveFailed(service: NsdServiceInfo, code: Int) =
                        finish(null, ConnectNsdFailure.from(code))
                }
                listener = resolver
                checkNotNull(nsd).resolveService(info, resolver)
            } catch (error: Exception) {
                fail(ConnectNsdFailure.from(error))
            }
        }

        private fun report(key: String, info: NsdServiceInfo) {
            val addresses = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
            known.update(key, connectEndpoint(info.attributes, addresses, info.port))
        }

        private fun fail(failure: ConnectNsdFailure = ConnectNsdFailure.OTHER) {
            stop()
            discoveryFailed(failure)
        }

        override fun onStartDiscoveryFailed(type: String, code: Int) = post { fail(ConnectNsdFailure.from(code)) }
        override fun onStopDiscoveryFailed(type: String, code: Int) = post { fail() }
        override fun onDiscoveryStopped(type: String) = post { fail() }
        override fun onDiscoveryStarted(type: String) = Unit
    }
}
