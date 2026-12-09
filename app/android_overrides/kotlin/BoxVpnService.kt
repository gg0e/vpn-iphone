package com.gg0e.vpn_iphone

// VpnService running the sing-box core. Platform parts adapted from
// sing-box-for-android (GPL-3.0).

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.OsConstants
import io.nekohasekai.libbox.BoxService
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.io.File
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.InterfaceAddress
import java.net.NetworkInterface
import io.nekohasekai.libbox.Notification as BoxNotification
import io.nekohasekai.libbox.NetworkInterface as BoxNetworkInterface

class BoxVpnService : VpnService(), PlatformInterface {

    companion object {
        private const val ACTION_STOP = "com.gg0e.vpn_iphone.STOP"
        private const val CHANNEL = "vpn"

        @Volatile var status = "disconnected"
        @Volatile var lastError: String? = null
        private val logLines = ArrayDeque<String>()

        fun addLog(line: String) = synchronized(logLines) {
            logLines.addLast(line)
            while (logLines.size > 300) logLines.removeFirst()
        }

        fun logs(): String = synchronized(logLines) { logLines.joinToString("\n") }

        fun requestStop(ctx: Context) {
            if (status == "disconnected") return
            ctx.startService(Intent(ctx, BoxVpnService::class.java).setAction(ACTION_STOP))
        }
    }

    private var box: BoxService? = null
    private var tun: ParcelFileDescriptor? = null
    private val cm by lazy { getSystemService(ConnectivityManager::class.java) }
    private var listener: InterfaceUpdateListener? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var defaultNetwork: Network? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopVpn()
            return START_NOT_STICKY
        }
        showNotification()
        if (box != null) return START_NOT_STICKY
        status = "connecting"
        lastError = null
        Thread { startBox() }.start()
        return START_NOT_STICKY
    }

    private fun startBox() {
        try {
            val config = File(filesDir, "config.json").readText()
            val base = File(filesDir, "sing-box").apply { mkdirs() }
            Libbox.setup(SetupOptions().also {
                it.basePath = base.path
                it.workingPath = File(base, "work").apply { mkdirs() }.path
                it.tempPath = File(cacheDir, "sing-box").apply { mkdirs() }.path
                it.fixAndroidStack = Build.VERSION.SDK_INT >= 28 || Build.VERSION.SDK_INT in 24..25
            })
            Libbox.setMemoryLimit(true)
            startNetworkMonitor()
            val service = Libbox.newService(config, this)
            service.start()
            box = service
            status = "connected"
        } catch (e: Throwable) {
            lastError = e.message ?: e.toString()
            addLog("error: $lastError")
            stopVpn()
        }
    }

    @Synchronized
    private fun stopVpn() {
        if (status == "disconnected" && box == null) {
            stopSelf()
            return
        }
        status = "disconnecting"
        try { box?.close() } catch (_: Throwable) {}
        box = null
        try { tun?.close() } catch (_: Throwable) {}
        tun = null
        stopNetworkMonitor()
        status = "disconnected"
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE) else @Suppress("DEPRECATION") stopForeground(true)
        stopSelf()
    }

    override fun onRevoke() = stopVpn()

    override fun onDestroy() {
        if (box != null) stopVpn()
        super.onDestroy()
    }

    private fun showNotification() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "VPN", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, BoxVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
        else @Suppress("DEPRECATION") Notification.Builder(this)
        val n = builder
            .setContentTitle("VPN شغال")
            .setContentText("اضغط حتى تفتح التطبيق")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "قطع", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(1, n)
        }
    }

    // ---- default network monitor ----

    private fun startNetworkMonitor() {
        defaultNetwork = cm.activeNetwork
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                defaultNetwork = network
                notifyDefault()
            }

            override fun onLost(network: Network) {
                if (defaultNetwork == network) {
                    defaultNetwork = null
                    notifyDefault()
                }
            }
        }
        callback = cb
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        when {
            Build.VERSION.SDK_INT >= 31 -> cm.registerBestMatchingNetworkCallback(request, cb, handler)
            Build.VERSION.SDK_INT >= 28 -> cm.requestNetwork(request, cb, handler)
            else -> cm.registerNetworkCallback(request, cb)
        }
    }

    private fun stopNetworkMonitor() {
        callback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        callback = null
        listener = null
    }

    private fun notifyDefault() {
        val l = listener ?: return
        val network = defaultNetwork
        Thread {
            if (network == null) {
                l.updateDefaultInterface("", -1, false, false)
                return@Thread
            }
            val name = cm.getLinkProperties(network)?.interfaceName ?: return@Thread
            for (i in 0 until 10) {
                try {
                    l.updateDefaultInterface(name, NetworkInterface.getByName(name).index, false, false)
                    return@Thread
                } catch (_: Exception) {
                    Thread.sleep(100)
                }
            }
        }.start()
    }

    // ---- PlatformInterface ----

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
        protect(fd)
    }

    override fun openTun(options: TunOptions): Int {
        if (prepare(this) != null) error("android: missing vpn permission")
        val builder = Builder().setSession("VPN").setMtu(options.mtu)
        if (Build.VERSION.SDK_INT >= 29) builder.setMetered(false)

        val v4 = options.inet4Address
        while (v4.hasNext()) v4.next().let { builder.addAddress(it.address(), it.prefix()) }
        val v6 = options.inet6Address
        while (v6.hasNext()) v6.next().let { builder.addAddress(it.address(), it.prefix()) }

        if (options.autoRoute) {
            builder.addDnsServer(options.dnsServerAddress.value)
            if (Build.VERSION.SDK_INT >= 33) {
                val r4 = options.inet4RouteAddress
                if (r4.hasNext()) {
                    while (r4.hasNext()) r4.next().let { builder.addRoute(IpPrefix(InetAddress.getByName(it.address()), it.prefix())) }
                } else if (options.inet4Address.hasNext()) {
                    builder.addRoute("0.0.0.0", 0)
                }
                val r6 = options.inet6RouteAddress
                if (r6.hasNext()) {
                    while (r6.hasNext()) r6.next().let { builder.addRoute(IpPrefix(InetAddress.getByName(it.address()), it.prefix())) }
                } else if (options.inet6Address.hasNext()) {
                    builder.addRoute("::", 0)
                }
                val e4 = options.inet4RouteExcludeAddress
                while (e4.hasNext()) e4.next().let { builder.excludeRoute(IpPrefix(InetAddress.getByName(it.address()), it.prefix())) }
                val e6 = options.inet6RouteExcludeAddress
                while (e6.hasNext()) e6.next().let { builder.excludeRoute(IpPrefix(InetAddress.getByName(it.address()), it.prefix())) }
            } else {
                val r4 = options.inet4RouteRange
                while (r4.hasNext()) r4.next().let { builder.addRoute(it.address(), it.prefix()) }
                val r6 = options.inet6RouteRange
                while (r6.hasNext()) r6.next().let { builder.addRoute(it.address(), it.prefix()) }
            }
        }

        val pfd = builder.establish() ?: error("android: the application is not prepared or is revoked")
        tun = pfd
        return pfd.fd
    }

    override fun writeLog(message: String) = addLog(message)

    override fun useProcFS(): Boolean = Build.VERSION.SDK_INT < 29

    override fun findConnectionOwner(
        ipProtocol: Int, sourceAddress: String, sourcePort: Int, destinationAddress: String, destinationPort: Int
    ): Int {
        if (Build.VERSION.SDK_INT < 29) error("not supported")
        val uid = cm.getConnectionOwnerUid(
            ipProtocol, InetSocketAddress(sourceAddress, sourcePort), InetSocketAddress(destinationAddress, destinationPort)
        )
        if (uid == Process.INVALID_UID) error("android: connection owner not found")
        return uid
    }

    override fun packageNameByUid(uid: Int): String {
        val packages = packageManager.getPackagesForUid(uid)
        if (packages.isNullOrEmpty()) error("android: package not found")
        return packages[0]
    }

    override fun uidByPackageName(packageName: String): Int = try {
        @Suppress("DEPRECATION")
        packageManager.getApplicationInfo(packageName, 0).uid
    } catch (e: PackageManager.NameNotFoundException) {
        error("android: package not found")
    }

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        this.listener = listener
        notifyDefault()
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        this.listener = null
    }

    override fun getInterfaces(): NetworkInterfaceIterator {
        val all = NetworkInterface.getNetworkInterfaces().toList()
        val out = mutableListOf<BoxNetworkInterface>()
        @Suppress("DEPRECATION")
        for (network in cm.allNetworks) {
            val lp = cm.getLinkProperties(network) ?: continue
            val caps = cm.getNetworkCapabilities(network) ?: continue
            val ni = all.find { it.name == lp.interfaceName } ?: continue
            val bi = BoxNetworkInterface()
            bi.name = lp.interfaceName
            bi.index = ni.index
            runCatching { bi.mtu = ni.mtu }
            bi.dnsServer = StringArray(lp.dnsServers.mapNotNull { it.hostAddress }.iterator())
            bi.type = when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> Libbox.InterfaceTypeWIFI
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> Libbox.InterfaceTypeCellular
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> Libbox.InterfaceTypeEthernet
                else -> Libbox.InterfaceTypeOther
            }
            bi.addresses = StringArray(ni.interfaceAddresses.map { it.toPrefix() }.iterator())
            var f = 0
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) f = OsConstants.IFF_UP or OsConstants.IFF_RUNNING
            if (ni.isLoopback) f = f or OsConstants.IFF_LOOPBACK
            if (ni.isPointToPoint) f = f or OsConstants.IFF_POINTOPOINT
            if (ni.supportsMulticast()) f = f or OsConstants.IFF_MULTICAST
            bi.flags = f
            bi.metered = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            out.add(bi)
        }
        return InterfaceArray(out.iterator())
    }

    override fun underNetworkExtension(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState? = null

    override fun clearDNSCache() {}

    override fun sendNotification(notification: BoxNotification) {}

    private class InterfaceArray(private val it: Iterator<BoxNetworkInterface>) : NetworkInterfaceIterator {
        override fun hasNext() = it.hasNext()
        override fun next() = it.next()
    }

    private class StringArray(private val it: Iterator<String>) : StringIterator {
        override fun len() = 0
        override fun hasNext() = it.hasNext()
        override fun next() = it.next()
    }

    private fun InterfaceAddress.toPrefix(): String =
        if (address is Inet6Address) "${Inet6Address.getByAddress(address.address).hostAddress}/$networkPrefixLength"
        else "${address.hostAddress}/$networkPrefixLength"
}
