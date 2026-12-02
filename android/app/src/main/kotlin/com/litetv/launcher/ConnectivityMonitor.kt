package com.litetv.launcher

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

internal class ConnectivityMonitor(context: Context) : EventChannel.StreamHandler {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var registered = false
    private var last: Map<String, Any?>? = null
    private val publish = Runnable { publishStatus() }
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = schedule()
        override fun onLost(network: Network) = schedule()
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = schedule()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        sink = events
        val connectivity = manager ?: run {
            events.success(mapOf("network" to "unknown", "vpn" to null))
            return
        }
        try {
            val request = NetworkRequest.Builder()
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build()
            connectivity.registerNetworkCallback(request, callback)
            registered = true
            publishStatus()
        } catch (_: RuntimeException) {
            events.success(mapOf("network" to "unknown", "vpn" to null))
        }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        last = null
        main.removeCallbacks(publish)
        if (registered) {
            manager?.unregisterNetworkCallback(callback)
            registered = false
        }
    }

    private fun schedule() {
        main.removeCallbacks(publish)
        main.postDelayed(publish, 120)
    }

    @Suppress("DEPRECATION")
    private fun publishStatus() {
        val events = sink ?: return
        val connectivity = manager ?: return
        val status = try {
            val active = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
            val network = when {
                active == null -> "offline"
                active.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) -> "online"
                else -> "limited"
            }
            val vpn = active?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true ||
                connectivity.allNetworks.any {
                    connectivity.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                }
            mapOf("network" to network, "vpn" to vpn)
        } catch (_: SecurityException) {
            mapOf("network" to "unknown", "vpn" to null)
        }
        if (status != last) {
            last = status
            events.success(status)
        }
    }
}