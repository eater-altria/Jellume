package app.altriayu.jellume

import android.net.nsd.NsdManager
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.InetAddress
import org.junit.Test

class ConnectTest {
    @Test
    fun onlyExplicitNsdDenialsReportPermissionFailure() {
        val denied = mapOf("denied" to true)
        val ordinary = mapOf("denied" to false)
        check(ConnectNsdFailure.from(7).event == denied)
        check(ConnectNsdFailure.from(SecurityException("private details")).event == denied)
        check(ConnectNsdFailure.from(IllegalStateException("permission denied")).event == ordinary)
        check(ConnectNsdFailure.from(NsdManager.FAILURE_ALREADY_ACTIVE) == ConnectNsdFailure.BUSY)
        for (code in listOf(-1, 0, 1, 2, 3, 4, 5, 6, 8, 255)) {
            check(ConnectNsdFailure.from(code).event == ordinary)
        }
    }

    @Test
    fun viewfinderFitsScreens() {
        // Rotated phones, tablets and the initial pre-camera measurement.
        check(scannerPreview(320, 400, 0, 0) == (320 to 400))
        check(scannerPreview(360, 480, 720, 1280) == (360 to 640))
        check(scannerPreview(480, 360, 1280, 720) == (640 to 360))
        check(scannerSide(1600, 2000, 2f) == 720f)
        for ((width, height) in listOf(310 to 226, 226 to 310, 1024 to 936, 512 to 1120)) {
            val (w, h) = scannerPreview(width, height, 1280, 720)
            check(w >= width && h >= height)
            check(kotlin.math.abs(w * 9 - h * 16) <= 16)
            check(scannerSide(width, height, 2f) in 1f..minOf(width, height).toFloat())
        }
    }

    @Test
    fun decodesHandsetRotationAndRejectsInvalidFrames() {
        val link = "http://192.0.2.1:5277/connect#synthetic"
        val size = 512
        val matrix = QRCodeWriter().encode(link, BarcodeFormat.QR_CODE, size, size)
        val frame = ByteArray(size * size) {
            if (matrix[it % size, it / size]) 0 else -1
        }
        check(decodeConnectQr(frame, size, size) == link)
        val rotated = ByteArray(frame.size) { frame[(it % size) * size + size - it / size - 1] }
        check(decodeConnectQr(rotated, size, size) == link)
        check(decodeConnectQr(ByteArray(frame.size), size, size) == null)
        check(decodeConnectQr(frame, size + 1, size) == null)
    }

    @Test
    fun discoveryFiltersAddressesAndMergesMatchingEndpoints() {
        val txt = mapOf("id" to "device".toByteArray(), "name" to "电视".toByteArray(), "v" to "1".toByteArray())
        val v4 = InetAddress.getByName("192.168.1.2")
        val v6 = InetAddress.getByName("fd00::1")
        val hosts = listOf(v6, v4)
        val record = checkNotNull(connectEndpoint(txt + ("extra" to byteArrayOf()), hosts + v4, 5277))
        val endpoint = record.event()
        check(endpoint.keys == setOf("name", "id", "address", "addresses", "version", "port"))
        check(endpoint["address"] == v6.hostAddress && endpoint["name"] == "电视")
        check(endpoint["addresses"] == listOf(v6.hostAddress, v4.hostAddress))
        val rejected = listOf("192.0.2.1", "2001:db8::1", "fe80::1", "169.254.1.1", "127.0.0.1",
            "172.15.1.1", "172.32.0.1", "100.64.0.1", "224.0.0.1", "::1").map(InetAddress::getByName)
        check(connectEndpoint(txt, rejected, 5277) == null)
        check(connectEndpoint(txt, rejected + v6, 5277)?.addresses == listOf(v6.hostAddress))
        for (ip in listOf("172.16.0.1", "172.31.0.1", "10.0.0.1", "fc00::2")) {
            check(InetAddress.getByName(ip).connectLanAddress() != null)
        }
        val events = mutableListOf<Pair<String, Map<String, Any>>>()
        val records = ConnectRecords { method, args -> events.add(method to args) }
        records.update("eth", connectEndpoint(txt, listOf(v4), 5277))
        records.update("wifi", connectEndpoint(txt, listOf(v6), 5277))
        check(events.last() == "found" to endpoint)
        records.update("wifi", connectEndpoint(txt, listOf(v6), 5278))
        check(events.last().second["addresses"] == listOf(v6.hostAddress))
        records.update("wifi", null)
        check(events.last().first == "found" && events.last().second["addresses"] == listOf(v4.hostAddress))
        records.update("eth", null)
        check(events.last() == "lost" to mapOf("id" to "device"))
        check(connectEndpoint(txt, listOf(InetAddress.getLoopbackAddress()), 5277) == null)
        check(connectEndpoint(txt, hosts, 0) == null)
        check(connectEndpoint(txt - "id", hosts, 5277) == null)
        check(connectEndpoint(txt + ("name" to byteArrayOf(-1)), hosts, 5277) == null)
    }

    @Test
    fun networkChangesOnlyWhenAddressSetOrLinkChanges() {
        val online = mapOf("wifi" to setOf("10.0.0.1", "fd00::1"))
        val networks = ConnectNetworks(online)
        check(!networks.changed(mapOf("wifi" to setOf("fd00::1", "10.0.0.1"))))
        check(networks.changed(emptyMap()))
        check(!networks.changed(emptyMap()))
        check(networks.changed(online))
        check(!networks.changed(online))
        check(networks.changed(mapOf("wifi" to setOf("10.0.0.2"))))
        check(networks.changed(mapOf("eth" to setOf("10.0.0.2"))))
    }

    @Test
    fun mediaCommandsHonorCapabilitiesAndPositionBounds() {
        val transport = ConnectTransport(mapOf(
            "playbackId" to "p1", "durationMs" to 10000L, "positionMs" to -1,
            "playing" to true, "rate" to 1.5, "seekable" to true, "hasNext" to true,
        ))
        check(transport.position == 0L && transport.speed == 1.5f)
        check(transport.command("pause") == mapOf(
            "action" to "playback.setPlaying", "payload" to mapOf("playbackId" to "p1", "playing" to false),
        ))
        check(transport.command("next")?.get("action") == "playback.next")
        check(transport.command("previous") == null)
        check(transport.command("stop") == null)
        check(transport.command("seek", 10001L)?.get("payload") == mapOf("playbackId" to "p1", "positionMs" to 10000L))
        val paused = ConnectTransport(mapOf("playbackId" to "p2", "hasPrevious" to true))
        check(paused.command("seek", 1) == null && paused.speed == 0f)
        check(paused.command("previous")?.get("payload") == mapOf("playbackId" to "p2"))
    }
}
