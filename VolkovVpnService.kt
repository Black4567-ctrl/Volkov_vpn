package com.volkov.volkov_vpn

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.system.OsConstants
import android.util.Base64
import android.util.Log
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.RoutePrefix
import io.nekohasekai.libbox.RoutePrefixIterator
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InterfaceAddress
import java.net.NetworkInterface
import java.security.KeyStore
import java.util.concurrent.Executors
import io.nekohasekai.libbox.NetworkInterface as LibboxNetworkInterface
import io.nekohasekai.libbox.Notification as LibboxNotification

class VolkovVpnService : VpnService(), PlatformInterface, CommandServerHandler {

    companion object {
        const val ACTION_START = "com.volkov.volkov_vpn.START"
        const val ACTION_STOP = "com.volkov.volkov_vpn.STOP"
        private const val CHANNEL_ID = "volkov_vpn"
        private const val NOTIFICATION_ID = 1
        private const val TAG = "VolkovVpn"

        @Volatile
        var instance: VolkovVpnService? = null
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val lock = Any()
    private var commandServer: CommandServer? = null
    private var tunFd: ParcelFileDescriptor? = null

    /** Если обычный protect() не доходит до сервера, дополнительно привязываем сокеты к сети. */
    @Volatile
    private var bindToNetwork = false

    private val protectCalls = java.util.concurrent.atomic.AtomicInteger()
    private val protectFailed = java.util.concurrent.atomic.AtomicInteger()
    private val bindOk = java.util.concurrent.atomic.AtomicInteger()
    private val bindFailed = java.util.concurrent.atomic.AtomicInteger()

    @Volatile
    private var started = false

    @Volatile
    private var running = false

    @Volatile
    private var shuttingDown = false

    // ---------------------------------------------------------------- жизненный цикл

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                showNotification("Подключение…")
                synchronized(lock) {
                    if (started) return START_NOT_STICKY
                    started = true
                }
                worker.execute { startVpn() }
            }
            ACTION_STOP -> shutdown()
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        // Пользователь отключил VPN в системных настройках.
        shutdown()
    }

    override fun onDestroy() {
        instance = null
        if (VpnBridge.status != "disconnected") VpnBridge.setStatus("disconnected")
        worker.shutdown()
        super.onDestroy()
    }

    fun stopVpn() = shutdown()

    private fun startVpn() {
        val config = VpnBridge.pendingConfig
        if (config.isNullOrBlank()) {
            shutdown("Пустая конфигурация")
            return
        }
        VpnBridge.setStatus("connecting")
        try {
            LibboxSetup.ensure(this)
            NetworkMonitor.start(this)
            val server = CommandServer(this, this)
            server.start()
            commandServer = server
            server.startOrReloadService(withLog(config), OverrideOptions())
            running = true
            diagnose()
            VpnBridge.setStatus("connected")
            showNotification("Подключено: ${VpnBridge.pendingName}")
        } catch (e: Throwable) {
            Log.e(TAG, "start failed", e)
            shutdown(e.message ?: e.toString())
        }
    }

    /**
     * Проверяем из сервиса, доходит ли сокет до сервера двумя способами
     * (protect() и привязка к сети), а также проходит ли TLS-рукопожатие.
     * Результат попадает в журнал; если работает только привязка к сети,
     * включаем её для всех сокетов ядра.
     */
    private fun diagnose() {
        val host = VpnBridge.pendingProbeHost
        val port = VpnBridge.pendingProbePort
        if (host.isEmpty() || port <= 0) return
        val sni = VpnBridge.pendingProbeSni
        val net = NetworkMonitor.currentNetwork()

        fun attempt(prepare: (java.net.Socket) -> Unit): Pair<Boolean, String> {
            val socket = java.net.Socket()
            return try {
                prepare(socket)
                val started = System.currentTimeMillis()
                socket.connect(java.net.InetSocketAddress(host, port), 3000)
                true to "ок, ${System.currentTimeMillis() - started} мс"
            } catch (e: Exception) {
                false to "ошибка (${e.javaClass.simpleName})"
            } finally {
                runCatching { socket.close() }
            }
        }

        var viaProtect: Pair<Boolean, String> = false to "не проверялось"
        var viaNetwork: Pair<Boolean, String> = false to "сеть не определена"
        var tls = ""
        val t1 = Thread {
            viaProtect = attempt { socket ->
                // Файловый дескриптор у java.net.Socket появляется только после bind/connect,
                // поэтому сначала bind, иначе protect() всегда вернёт false.
                socket.bind(java.net.InetSocketAddress(0))
                if (!protect(socket)) throw java.io.IOException("protect=false")
            }
        }
        val t2 = Thread {
            if (net != null) viaNetwork = attempt { net.bindSocket(it) }
        }
        val t3 = Thread {
            if (net != null && sni.isNotEmpty()) tls = tlsAttempt(net, host, port, sni)
        }
        t1.start()
        t2.start()
        t3.start()
        t1.join(6000)
        t2.join(6000)
        t3.join(6000)

        VpnBridge.reportNote("Проверка из сервиса: protect — ${viaProtect.second}; привязка к сети — ${viaNetwork.second}")
        if (tls.isNotEmpty()) VpnBridge.reportNote("TLS-рукопожатие с сервером в обход туннеля: $tls")
        if (!viaProtect.first && viaNetwork.first) {
            bindToNetwork = true
            VpnBridge.reportNote("Включаю привязку сокетов ядра к сети")
        }
    }

    /** Настоящее TLS-рукопожатие с сервером (без данных): показывает, не режет ли сеть соединение. */
    private fun tlsAttempt(net: android.net.Network, host: String, port: Int, sni: String): String {
        val raw = java.net.Socket()
        return try {
            net.bindSocket(raw)
            val started = System.currentTimeMillis()
            raw.connect(java.net.InetSocketAddress(host, port), 3000)
            val factory = javax.net.ssl.SSLSocketFactory.getDefault() as javax.net.ssl.SSLSocketFactory
            val ssl = factory.createSocket(raw, sni, port, true) as javax.net.ssl.SSLSocket
            ssl.soTimeout = 4000
            val params = ssl.sslParameters
            params.serverNames = listOf(javax.net.ssl.SNIHostName(sni))
            ssl.sslParameters = params
            ssl.startHandshake()
            "ок (${ssl.session.protocol}, ${System.currentTimeMillis() - started} мс)"
        } catch (e: javax.net.ssl.SSLHandshakeException) {
            "сервер ответил на рукопожатие, но сертификат не принят"
        } catch (e: Exception) {
            "нет ответа (${e.javaClass.simpleName})"
        } finally {
            runCatching { raw.close() }
        }
    }

    /** Просим ядро писать журнал в файл, чтобы его можно было показать в приложении. */
    private fun withLog(config: String): String {
        val file = LibboxSetup.logFile(this)
        runCatching { file.delete() }
        return try {
            val root = org.json.JSONObject(config)
            val log = root.optJSONObject("log") ?: org.json.JSONObject().also { root.put("log", it) }
            log.put("level", "info")
            log.put("timestamp", true)
            log.put("output", file.path)
            root.toString()
        } catch (e: Exception) {
            config
        }
    }

    private fun shutdown(error: String? = null) {
        synchronized(lock) {
            if (shuttingDown) return
            shuttingDown = true
        }
        if (protectCalls.get() > 0) {
            VpnBridge.reportNote(
                "Сокеты ядра: protect вызван ${protectCalls.get()} раз, не удался ${protectFailed.get()}; " +
                    "привязка к сети: ок ${bindOk.get()}, ошибок ${bindFailed.get()}",
            )
        }
        if (error != null) VpnBridge.reportError(error)
        if (running) VpnBridge.setStatus("disconnecting")
        worker.execute {
            runCatching { commandServer?.closeService() }
            runCatching { commandServer?.close() }
            commandServer = null
            runCatching { tunFd?.close() }
            tunFd = null
            NetworkMonitor.stop()
            running = false
            VpnBridge.setStatus("disconnected")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    // ---------------------------------------------------------------- уведомление

    private fun showNotification(text: String) {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Volkov_VPN", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            android.app.Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            android.app.Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle("Volkov_VPN")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    // ---------------------------------------------------------------- CommandServerHandler

    override fun serviceStop() = shutdown()

    override fun serviceReload() {
        // Перезагрузка «на лету» не используется: для смены сервера переподключаемся.
    }

    override fun getSystemProxyStatus(): SystemProxyStatus? {
        val status = SystemProxyStatus()
        status.available = false
        status.enabled = false
        return status
    }

    override fun setSystemProxyEnabled(isEnabled: Boolean) {}

    override fun writeDebugMessage(message: String?) {
        Log.d("sing-box", message ?: "")
    }

    // ---------------------------------------------------------------- PlatformInterface

    override fun localDNSTransport(): LocalDNSTransport? = null

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
        protectCalls.incrementAndGet()
        if (!protect(fd)) protectFailed.incrementAndGet()
        if (bindToNetwork) {
            val net = NetworkMonitor.currentNetwork()
            if (net == null) {
                bindFailed.incrementAndGet()
                return
            }
            try {
                val dup = ParcelFileDescriptor.fromFd(fd)
                try {
                    net.bindSocket(dup.fileDescriptor)
                    bindOk.incrementAndGet()
                } finally {
                    dup.close()
                }
            } catch (e: Exception) {
                bindFailed.incrementAndGet()
            }
        }
    }

    override fun openTun(options: TunOptions): Int {
        if (prepare(this) != null) error("android: нет разрешения на VPN")

        val builder = Builder().setSession("Volkov_VPN").setMtu(options.mtu)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)

        val has4 = options.inet4Address.hasNext()
        val has6 = options.inet6Address.hasNext()
        options.inet4Address.each { builder.addAddress(it.address(), it.prefix()) }
        options.inet6Address.each { builder.addAddress(it.address(), it.prefix()) }

        if (options.autoRoute) {
            builder.addDnsServer(options.dnsServerAddress.value)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                var any4 = false
                var any6 = false
                options.inet4RouteAddress.each { builder.addRoute(it.ipPrefix()); any4 = true }
                options.inet6RouteAddress.each { builder.addRoute(it.ipPrefix()); any6 = true }
                if (!any4 && has4) builder.addRoute("0.0.0.0", 0)
                if (!any6 && has6) builder.addRoute("::", 0)
                options.inet4RouteExcludeAddress.each { builder.excludeRoute(it.ipPrefix()) }
                options.inet6RouteExcludeAddress.each { builder.excludeRoute(it.ipPrefix()) }
            } else {
                options.inet4RouteRange.each { builder.addRoute(it.address(), it.prefix()) }
                options.inet6RouteRange.each { builder.addRoute(it.address(), it.prefix()) }
            }
        }

        val pfd = builder.establish() ?: error("android: VPN не создан (разрешение отозвано?)")
        tunFd = pfd
        return pfd.fd
    }

    override fun useProcFS(): Boolean = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner = throw UnsupportedOperationException("правила по приложениям не используются")

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        NetworkMonitor.setListener(listener)
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        NetworkMonitor.setListener(null)
    }

    override fun getInterfaces(): NetworkInterfaceIterator {
        val cm = getSystemService(ConnectivityManager::class.java)
        val javaInterfaces = NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
        val result = mutableListOf<LibboxNetworkInterface>()
        for (network in cm.allNetworks) {
            val link = cm.getLinkProperties(network) ?: continue
            val caps = cm.getNetworkCapabilities(network) ?: continue
            val name = link.interfaceName ?: continue
            val java = javaInterfaces.firstOrNull { it.name == name } ?: continue

            val item = LibboxNetworkInterface()
            item.name = name
            item.index = java.index
            item.mtu = runCatching { java.mtu }.getOrDefault(1500)
            item.dnsServer = StringArray(link.dnsServers.mapNotNull { it.hostAddress }.iterator())
            item.addresses = StringArray(java.interfaceAddresses.map { it.toPrefix() }.iterator())
            item.type = when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> Libbox.InterfaceTypeWIFI
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> Libbox.InterfaceTypeCellular
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> Libbox.InterfaceTypeEthernet
                else -> Libbox.InterfaceTypeOther
            }
            var flags = 0
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                flags = OsConstants.IFF_UP or OsConstants.IFF_RUNNING
            }
            if (java.isLoopback) flags = flags or OsConstants.IFF_LOOPBACK
            if (java.isPointToPoint) flags = flags or OsConstants.IFF_POINTOPOINT
            if (java.supportsMulticast()) flags = flags or OsConstants.IFF_MULTICAST
            item.flags = flags
            item.metered = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            result.add(item)
        }
        return InterfaceArray(result.iterator())
    }

    override fun underNetworkExtension(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState? = null

    override fun systemCertificates(): StringIterator {
        val pems = mutableListOf<String>()
        val store = KeyStore.getInstance("AndroidCAStore")
        store.load(null, null)
        val aliases = store.aliases()
        while (aliases.hasMoreElements()) {
            val cert = store.getCertificate(aliases.nextElement()) ?: continue
            pems.add(
                "-----BEGIN CERTIFICATE-----\n" +
                    Base64.encodeToString(cert.encoded, Base64.NO_WRAP) +
                    "\n-----END CERTIFICATE-----",
            )
        }
        return StringArray(pems.iterator())
    }

    override fun clearDNSCache() {}

    override fun sendNotification(notification: LibboxNotification) {}

    // ---------------------------------------------------------------- вспомогательное

    private inline fun RoutePrefixIterator.each(action: (RoutePrefix) -> Unit) {
        while (hasNext()) action(next())
    }

    @android.annotation.TargetApi(Build.VERSION_CODES.TIRAMISU)
    private fun RoutePrefix.ipPrefix(): IpPrefix =
        IpPrefix(InetAddress.getByName(address()), prefix())

    private fun InterfaceAddress.toPrefix(): String {
        val host = if (address is Inet6Address) {
            Inet6Address.getByAddress(address.address).hostAddress
        } else {
            address.hostAddress
        }
        return "$host/$networkPrefixLength"
    }

    private class StringArray(private val iterator: Iterator<String>) : StringIterator {
        override fun len(): Int = 0

        override fun hasNext(): Boolean = iterator.hasNext()

        override fun next(): String = iterator.next()
    }

    private class InterfaceArray(private val iterator: Iterator<LibboxNetworkInterface>) : NetworkInterfaceIterator {
        override fun hasNext(): Boolean = iterator.hasNext()

        override fun next(): LibboxNetworkInterface = iterator.next()
    }
}
