package dev.orchardmesh.orchard_mesh

import android.Manifest.permission
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Handler
import java.net.Inet4Address

private typealias NetworkReply = (Any?, String?) -> Unit

/** Hosts a Wi-Fi Direct group that non-Android devices join as normal WPA2
 * Wi-Fi, or joins a network hosted by another Orchard Mesh device. */
class DirectNetwork(private val activity: Activity, private val onLost: () -> Unit) {
    companion object { const val PERMISSION = 41765 }

    private val handler = Handler(activity.mainLooper)
    private val p2p = activity.getSystemService(WifiP2pManager::class.java)
    private val connectivity = activity.getSystemService(ConnectivityManager::class.java)
    private var channel: WifiP2pManager.Channel? = null
    private var hosting = false
    private var groupWatch: BroadcastReceiver? = null
    private var joined: ConnectivityManager.NetworkCallback? = null
    private var lock: WifiManager.WifiLock? = null
    private var pending: NetworkReply? = null
    private var afterPermission: (() -> Unit)? = null
    private val permissions = if (Build.VERSION.SDK_INT >= 33) {
        arrayOf(permission.NEARBY_WIFI_DEVICES)
    } else {
        arrayOf(permission.ACCESS_COARSE_LOCATION, permission.ACCESS_FINE_LOCATION)
    }

    private fun allowed() = permissions.all {
        activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    fun permissionResult() {
        val next = afterPermission ?: return
        afterPermission = null
        if (allowed()) next() else finish(error = "Allow nearby device access to use a direct network.")
    }

    fun handle(method: String, args: Any?, reply: NetworkReply) {
        if (method == "leave") {
            dispose()
            return reply(null, null)
        }
        if (pending != null || hosting || joined != null) {
            return reply(null, "A direct network is already in use.")
        }
        if (method == "attach") {
            pending = reply
            return attach(args as String)
        }
        val values = args as Map<*, *>
        val name = values["name"] as String
        val password = values["password"] as String
        pending = reply
        val start = {
            try {
                when (method) {
                    "create" -> create(name, password, reply)
                    "join" -> join(name, password)
                    else -> finish(error = "Unsupported direct network operation.")
                }
            } catch (_: SecurityException) {
                finish(error = "Check nearby device permissions and Location settings.")
            } catch (_: IllegalArgumentException) {
                finish(error = "The network name or password is invalid.")
            }
        }
        if (allowed()) start() else {
            afterPermission = start
            activity.requestPermissions(permissions, PERMISSION)
        }
    }

    private fun create(name: String, password: String, reply: NetworkReply) {
        val wifi = p2p
        if (wifi == null || !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)) {
            return finish(error = "This device cannot create a direct network. Join one instead.")
        }
        val link = wifi.initialize(activity.applicationContext, activity.mainLooper) {
            val active = hosting && pending == null
            if (active) {
                release()
                onLost()
            } else {
                finish(error = "Wi-Fi stopped. Turn it on and try again.")
            }
        } ?: return finish(error = "Could not start Wi-Fi Direct.")
        channel = link
        handler.postDelayed({
            if (pending === reply) finish(error = "Creating the network timed out. Check Wi-Fi and Location.")
        }, 20000)
        wifi.requestGroupInfo(link) { existing ->
            if (pending !== reply) return@requestGroupInfo
            if (existing != null) {
                finish(error = "Leave the other Wi-Fi Direct group first.")
            } else {
                startGroup(wifi, link, name, password, reply, prefer5GHz = true)
            }
        }
    }

    private fun startGroup(
        wifi: WifiP2pManager, link: WifiP2pManager.Channel, name: String, password: String,
        reply: NetworkReply, prefer5GHz: Boolean
    ) {
        val listener = object : WifiP2pManager.ActionListener {
            override fun onSuccess() {
                if (pending !== reply) {
                    // Too late: drop this group without touching a newer request.
                    wifi.removeGroup(link, null)
                    return
                }
                hosting = true
                awaitGroup(wifi, link, reply)
            }
            override fun onFailure(reason: Int) {
                if (pending !== reply) return
                if (prefer5GHz && Build.VERSION.SDK_INT >= 29) {
                    startGroup(wifi, link, name, password, reply, prefer5GHz = false)
                } else {
                    finish(error = "Could not create the network ($reason). Turn on Wi-Fi and Location.")
                }
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                val band = if (prefer5GHz) WifiP2pConfig.GROUP_OWNER_BAND_5GHZ
                    else WifiP2pConfig.GROUP_OWNER_BAND_AUTO
                val config = WifiP2pConfig.Builder().setNetworkName(name).setPassphrase(password)
                    .setGroupOperatingBand(band).build()
                wifi.createGroup(link, config, listener)
            } else {
                wifi.createGroup(link, listener)
            }
        } catch (_: SecurityException) {
            finish(error = "Check nearby device permissions and Location settings.")
        }
    }

    private fun awaitGroup(wifi: WifiP2pManager, link: WifiP2pManager.Channel, reply: NetworkReply) {
        val retry = { handler.postDelayed({
            if (pending === reply) awaitGroup(wifi, link, reply)
        }, 400) }
        try {
            wifi.requestGroupInfo(link) { group ->
                if (pending !== reply) return@requestGroupInfo
                val ssid = group?.networkName
                val key = group?.passphrase
                if (group?.isGroupOwner != true || ssid == null || key == null) {
                    retry()
                    return@requestGroupInfo
                }
                wifi.requestConnectionInfo(link) { info ->
                    if (pending !== reply) return@requestConnectionInfo
                    val address = info?.groupOwnerAddress
                    if (info?.groupFormed != true || address !is Inet4Address) {
                        retry()
                    } else {
                        holdLowLatency()
                        watchGroup(wifi, link)
                        finish(mapOf("name" to ssid, "password" to key, "address" to address.hostAddress))
                    }
                }
            }
        } catch (_: SecurityException) {
            finish(error = "Check nearby device permissions and Location settings.")
        }
    }

    // Turning Wi-Fi off removes the group without any other notice.
    private fun watchGroup(wifi: WifiP2pManager, link: WifiP2pManager.Channel) {
        val watch = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (groupWatch !== this) return
                try {
                    wifi.requestGroupInfo(link) { group ->
                        if (groupWatch === this && group == null) {
                            release()
                            onLost()
                        }
                    }
                } catch (_: SecurityException) {
                    // Permission revoked. Leaving still cleans up.
                }
            }
        }
        groupWatch = watch
        // A system broadcast, so it needs no exported flag.
        activity.registerReceiver(
            watch, IntentFilter(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
        )
    }

    private fun join(name: String, password: String) {
        val manager = connectivity
        if (Build.VERSION.SDK_INT < 29 || manager == null) {
            return finish(error = "Join it from Wi-Fi settings, then choose \"Already joined\".")
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(
                WifiNetworkSpecifier.Builder().setSsid(name).setWpa2Passphrase(password).build()
            ).build()
        request(manager, request, null, 60000,
            "Could not join. Check the name and password, and keep the devices close.")
    }

    // A network joined in system settings still needs this process bound to it,
    // because Android keeps using mobile data when Wi-Fi has no internet.
    private fun attach(address: String) {
        val manager = connectivity ?: return finish(error = "Wi-Fi is unavailable.")
        val failure = "Could not use this Wi-Fi network. Rejoin it in Wi-Fi settings and try again."
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        // The timeout overload of requestNetwork needs API 26.
        handler.postDelayed({ if (pending != null) finish(error = failure) }, 8000)
        request(manager, request, address, null, failure)
    }

    private fun request(
        manager: ConnectivityManager, request: NetworkRequest, expected: String?,
        timeout: Int?, failure: String
    ) {
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var bound: Network? = null
            override fun onAvailable(network: Network) {
                // Before API 26 Android does not send the properties of a
                // network that was already connected.
                manager.getLinkProperties(network)?.let { onLinkPropertiesChanged(network, it) }
            }
            override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
                val address = link.linkAddresses.map { it.address }.firstOrNull {
                    it is Inet4Address && (expected == null || it.hostAddress == expected)
                } ?: return
                handler.post {
                    if (joined !== this || pending == null) return@post
                    // This network has no internet, so Android would not route to it by default.
                    manager.bindProcessToNetwork(network)
                    bound = network
                    holdLowLatency()
                    finish(mapOf("address" to address.hostAddress))
                }
            }
            override fun onUnavailable() {
                handler.post {
                    if (joined !== this) return@post
                    joined = null
                    finish(error = failure)
                }
            }
            override fun onLost(network: Network) {
                handler.post {
                    if (joined !== this || (bound != null && bound != network)) return@post
                    if (pending != null) {
                        if (expected == null) finish(error = failure)
                    } else {
                        release()
                        onLost()
                    }
                }
            }
        }
        joined = callback
        if (timeout != null && Build.VERSION.SDK_INT >= 26) {
            manager.requestNetwork(request, callback, timeout)
        } else {
            manager.requestNetwork(request, callback)
        }
    }

    // Stops the radio from batching packets while the app is in the foreground.
    private fun holdLowLatency() {
        val wifi = activity.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        @Suppress("DEPRECATION")
        val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            else WifiManager.WIFI_MODE_FULL_HIGH_PERF
        lock = wifi?.createWifiLock(mode, "orchard-mesh")?.apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun finish(value: Any? = null, error: String? = null) {
        val reply = pending ?: return
        pending = null
        handler.removeCallbacksAndMessages(null)
        if (error != null) release()
        reply(value, error)
    }

    private fun release() {
        groupWatch?.let { activity.unregisterReceiver(it) }
        groupWatch = null
        lock?.let { if (it.isHeld) it.release() }
        lock = null
        joined?.let {
            connectivity?.bindProcessToNetwork(null)
            try { connectivity?.unregisterNetworkCallback(it) } catch (_: IllegalArgumentException) {}
        }
        joined = null
        channel?.let { link ->
            if (hosting) p2p?.removeGroup(link, null)
            // Closing the channel also drops a group that is still forming.
            if (Build.VERSION.SDK_INT >= 27) link.close()
        }
        channel = null
        hosting = false
    }

    fun dispose() {
        afterPermission = null
        if (pending != null) finish(error = "The direct network was closed.") else release()
    }
}
