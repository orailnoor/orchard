package dev.orchardmesh.orchard_mesh

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var wifi: DirectWifi? = null
    private var network: DirectNetwork? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val direct = DirectWifi(this)
        wifi = direct
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "orchard_mesh/direct_wifi")
            .setMethodCallHandler { call, result ->
                direct.handle(call.method, call.arguments) { value, reason ->
                    if (reason == null) result.success(value)
                    else result.error("direct_wifi", reason, null)
                }
            }
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "orchard_mesh/direct_network")
        val hub = DirectNetwork(this) { channel.invokeMethod("lost", null) }
        network = hub
        channel.setMethodCallHandler { call, result ->
                hub.handle(call.method, call.arguments) { value, reason ->
                    if (reason == null) result.success(value)
                    else result.error("direct_network", reason, null)
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == DirectWifi.PERMISSION) wifi?.permissionResult()
        if (requestCode == DirectNetwork.PERMISSION) network?.permissionResult()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        wifi?.dispose()
        wifi = null
        network?.dispose()
        network = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
