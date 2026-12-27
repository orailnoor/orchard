package dev.orchardmesh.orchard_mesh

import android.Manifest.permission
import android.app.Activity
import android.content.pm.PackageManager
import android.net.wifi.WpsInfo
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pManager
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceInfo
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceRequest
import android.os.Build
import android.os.Handler
import java.net.Inet4Address

private typealias Reply = (Any?, String?) -> Unit

/** The worker owns an autonomous group. Only its port and a short certificate
 * fingerprint are advertised. Authentication remains in the Dart TLS client. */
class DirectWifi(private val activity: Activity) {
    companion object {
        const val PERMISSION = 41764
        private const val SERVICE = "_orchard-p2p._tcp"
        private val instance = Regex("orchard-([a-f0-9]{12})-([0-9]{1,5})")
    }

    private data class Worker(val name: String, val address: String, val port: Int)
    private val workers = mutableMapOf<String, Worker>()
    private val handler = Handler(activity.mainLooper)
    private var channel: WifiP2pManager.Channel? = null
    private var group: String? = null
    private var advertising = false
    private var joining = false
    private var pending: Reply? = null
    private var permissionGranted: (() -> Unit)? = null
    private val manager = activity.getSystemService(WifiP2pManager::class.java)
    private val permissions = if (Build.VERSION.SDK_INT >= 33) {
        arrayOf(permission.NEARBY_WIFI_DEVICES)
    } else {
        arrayOf(permission.ACCESS_COARSE_LOCATION, permission.ACCESS_FINE_LOCATION)
    }

    private fun hasPermission() = permissions.all {
        activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    fun permissionResult() {
        val resume = permissionGranted ?: return
        permissionGranted = null
        if (hasPermission()) resume()
        else finish(error = "Allow nearby device access for Wi-Fi Direct or use the local network.")
    }

    fun handle(method: String, args: Any?, reply: Reply) {
        when (method) {
            "dispose", "stopAdvertising", "close" -> {
                if (method == "dispose" || (method == "stopAdvertising" && advertising)
                    || (method == "close" && args == group)) dispose()
                return reply(null, null)
            }
        }
        if (pending != null || group != null) {
            return reply(null, "Wi-Fi Direct is already in use.")
        }
        val wifi = manager
        if (wifi == null || !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)) {
            return reply(null, "This device has no Wi-Fi Direct support. Use the local network.")
        }
        pending = reply
        val start = {
            try {
                val link = channel ?: wifi.initialize(activity.applicationContext, activity.mainLooper) {
                    channel = null
                    finish(error = "Wi-Fi Direct stopped. Check Wi-Fi and try again.")
                    group = null
                    advertising = false
                    joining = false
                }
                if (link == null) {
                    finish(error = "Could not initialize Wi-Fi Direct.")
                } else {
                    channel = link
                    handler.postDelayed({
                        if (pending === reply) finish(error = "Wi-Fi Direct timed out. Check Wi-Fi and Location.")
                    }, if (method == "connect") 45000L else 16000L)
                    wifi.requestConnectionInfo(link) { info ->
                        if (pending !== reply) return@requestConnectionInfo
                        if (info?.groupFormed == true) {
                            finish(error = "Leave the other Wi-Fi Direct group before connecting.")
                            return@requestConnectionInfo
                        }
                        when (method) {
                            "advertise" -> advertise(wifi, link, args as Map<*, *>, reply)
                            "discover" -> discover(wifi, link, reply)
                            "connect" -> join(wifi, link, args as String, reply)
                            else -> finish(error = "Unsupported Wi-Fi Direct operation.")
                        }
                    }
                }
            } catch (_: SecurityException) {
                finish(error = "Check Wi-Fi Direct permissions and Location settings.")
            }
            Unit
        }
        if (hasPermission()) start()
        else {
            permissionGranted = start
            activity.requestPermissions(permissions, PERMISSION)
        }
    }

    private fun action(reply: Reply, success: () -> Unit) = object : WifiP2pManager.ActionListener {
        override fun onSuccess() { if (pending === reply) success() }
        override fun onFailure(reason: Int) {
            if (pending === reply) finish(error =
                "Wi-Fi Direct failed ($reason). Enable Wi-Fi and Location or use the local network.")
        }
    }

    private fun advertise(
        wifi: WifiP2pManager, link: WifiP2pManager.Channel, args: Map<*, *>, reply: Reply
    ) {
        val id = args["id"] as String
        val service = WifiP2pDnsSdServiceInfo.newInstance(
            "orchard-$id-${args["port"]}", SERVICE, mapOf("v" to "1")
        )
        wifi.addLocalService(link, service, action(reply) {
            wifi.createGroup(link, action(reply) {
                group = id
                advertising = true
                waitForGroup(wifi, link, reply, null)
            })
        })
    }

    private fun discover(wifi: WifiP2pManager, link: WifiP2pManager.Channel, reply: Reply) {
        workers.clear()
        wifi.setDnsSdResponseListeners(link, { name, type, device ->
            if (pending !== reply || !type.trimEnd('.').equals("$SERVICE.local", true))
                return@setDnsSdResponseListeners
            val match = instance.matchEntire(name) ?: return@setDnsSdResponseListeners
            val port = match.groupValues[2].toInt()
            if (port in 1..65535 && workers.size < 32) {
                workers[match.groupValues[1]] =
                    Worker(device.deviceName ?: "Android", device.deviceAddress, port)
            }
        }, null)
        val request = WifiP2pDnsSdServiceRequest.newInstance(SERVICE)
        wifi.addServiceRequest(link, request, action(reply) {
            wifi.discoverServices(link, action(reply) {
                handler.postDelayed({
                    if (pending === reply) {
                        wifi.stopPeerDiscovery(link, null)
                        wifi.clearServiceRequests(link, null)
                        finish(workers.map { (id, worker) -> mapOf("id" to id, "name" to worker.name) })
                    }
                }, 7000)
            })
        })
    }

    private fun join(wifi: WifiP2pManager, link: WifiP2pManager.Channel, id: String, reply: Reply) {
        val worker = workers[id] ?: return finish(error = "Worker unavailable. Retry pairing.")
        val config = WifiP2pConfig().apply {
            deviceAddress = worker.address
            groupOwnerIntent = 0
            wps.setup = WpsInfo.PBC
        }
        wifi.connect(link, config, action(reply) {
            joining = true
            group = id
            waitForGroup(wifi, link, reply, worker)
        })
    }

    // A successful createGroup/connect callback only acknowledges initiation.
    // Poll until Android has configured the actual peer network.
    private fun waitForGroup(
        wifi: WifiP2pManager, link: WifiP2pManager.Channel, reply: Reply, worker: Worker?
    ) {
        wifi.requestConnectionInfo(link) { info ->
            if (pending !== reply) return@requestConnectionInfo
            val address = info?.groupOwnerAddress
            if (info?.groupFormed != true || address == null) {
                handler.postDelayed({
                    if (pending === reply) waitForGroup(wifi, link, reply, worker)
                }, 400)
            } else if (info.isGroupOwner != (worker == null) || address !is Inet4Address) {
                finish(error = "Android could not establish an IPv4 worker group. Try the local network.")
            } else {
                joining = false
                finish(worker?.let { mapOf("address" to address.hostAddress, "port" to it.port) })
            }
        }
    }

    private fun finish(value: Any? = null, error: String? = null) {
        val result = pending ?: return
        pending = null
        handler.removeCallbacksAndMessages(null)
        if (error != null) clearGroup()
        result(value, error)
    }

    private fun clearGroup() {
        channel?.let { link ->
            try {
                manager?.clearServiceRequests(link, null)
                manager?.clearLocalServices(link, null)
                if (joining) manager?.cancelConnect(link, null)
                if (group != null) manager?.removeGroup(link, null)
            } catch (_: SecurityException) {
                // Permission revoked during teardown.
            }
        }
        joining = false
        advertising = false
        group = null
    }

    fun dispose() {
        permissionGranted = null
        if (pending != null) finish(error = "Wi-Fi Direct stopped.") else clearGroup()
        workers.clear()
        if (Build.VERSION.SDK_INT >= 27) channel?.close()
        channel = null
    }
}
