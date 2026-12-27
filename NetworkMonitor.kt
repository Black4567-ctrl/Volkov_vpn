package com.volkov.volkov_vpn

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.nekohasekai.libbox.InterfaceUpdateListener
import java.net.NetworkInterface
import java.util.concurrent.Executors

/**
 * Следит за «настоящей» сетью (Wi‑Fi / мобильная), а не за самим VPN,
 * и сообщает ядру, через какой интерфейс выходить в интернет.
 */
object NetworkMonitor {
    private var manager: ConnectivityManager? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private val handler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()

    @Volatile
    private var network: Network? = null

    @Volatile
    private var listener: InterfaceUpdateListener? = null

    @Synchronized
    fun start(context: Context) {
        if (callback != null) return
        val cm = context.getSystemService(ConnectivityManager::class.java)
        manager = cm

        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .build()

        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                this@NetworkMonitor.network = network
                executor.execute { push() }
            }

            override fun onLost(network: Network) {
                if (this@NetworkMonitor.network == network) {
                    this@NetworkMonitor.network = null
                    executor.execute { push() }
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: android.net.LinkProperties) {
                if (this@NetworkMonitor.network == network) executor.execute { push() }
            }
        }
        callback = cb

        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
                cm.registerBestMatchingNetworkCallback(request, cb, handler)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P ->
                cm.requestNetwork(request, cb, handler)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O ->
                cm.registerDefaultNetworkCallback(cb, handler)
            else ->
                cm.registerDefaultNetworkCallback(cb)
        }
        network = cm.activeNetwork
    }

    @Synchronized
    fun stop() {
        val cb = callback ?: return
        runCatching { manager?.unregisterNetworkCallback(cb) }
        callback = null
        network = null
        listener = null
    }

    fun currentNetwork(): Network? = network

    fun setListener(value: InterfaceUpdateListener?) {
        listener = value
        if (value != null) executor.execute { push() }
    }

    private fun push() {
        val l = listener ?: return
        val net = network
        val name = net?.let { manager?.getLinkProperties(it)?.interfaceName }
        if (name == null) {
            l.updateDefaultInterface("", -1, false, false)
            return
        }
        var index = -1
        for (attempt in 0 until 10) {
            index = runCatching { NetworkInterface.getByName(name)?.index ?: -1 }.getOrDefault(-1)
            if (index >= 0) break
            Thread.sleep(100)
        }
        l.updateDefaultInterface(name, index, false, false)
    }
}
