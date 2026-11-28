package dev.raah.raah

import android.app.Notification as AndroidNotification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.UserManager
import android.system.OsConstants
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterface as BoxNetworkInterface
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.Notification
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.util.concurrent.Executors

/** Android owns the TUN descriptor; libbox owns protocol and routing execution. */
class RaahVpnService : VpnService(), PlatformInterface, CommandServerHandler {
    companion object {
        const val ACTION_CONNECT = "dev.raah.vpn.CONNECT"
        const val ACTION_STOP = "dev.raah.vpn.STOP"
        const val ACTION_BOOT_RESTORE = "dev.raah.vpn.BOOT_RESTORE"
        const val ACTION_TILE_CONNECT = "dev.raah.vpn.TILE_CONNECT"
        const val EXTRA_TILE_GENERATION = "dev.raah.vpn.TILE_GENERATION"
        private const val CHANNEL = "raah.vpn"
        private const val NOTIFICATION = 8011
        @Volatile var instance: RaahVpnService? = null
            private set
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile var latencySession: LatencyProbe.Session? = null
        private set
    private var startupTimeout: Runnable? = null
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }
    private val networkDns = PhysicalDnsTransport { connectivity.physicalNetwork() }
    @Volatile private var server: CommandServer? = null
    @Volatile private var tunnel: ParcelFileDescriptor? = null
    @Volatile private var request: VpnRuntime.Request? = null
    @Volatile private var interfaceListener: InterfaceUpdateListener? = null
    private var monitorRegistered = false
    private var foreground = false
    @Volatile private var restorationQueued = false
    @Volatile private var runtimeGeneration: Long? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        VpnRuntime.initialize(applicationContext)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Raah VPN", NotificationManager.IMPORTANCE_LOW),
            )
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            disconnect()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_BOOT_RESTORE &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || !runCatching { isAlwaysOn }.getOrDefault(false))) {
            if (server != null || tunnel != null || restorationQueued) return START_STICKY
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (VpnRuntime.status()["state"] in setOf("connecting", "connected") &&
            (restorationQueued || request?.let { VpnRuntime.isCurrent(it) } == true)) return START_STICKY
        val fromTile = intent?.action == ACTION_TILE_CONNECT
        val tileGeneration = intent?.getLongExtra(EXTRA_TILE_GENERATION, -1L) ?: -1L
        val next = VpnRuntime.pending?.takeIf { intent?.action == ACTION_CONNECT && VpnRuntime.isCurrent(it) }
        // A retained TUN can only be released explicitly or handed off to a new connection.
        if (next == null && tunnel != null) return START_STICKY
        if (fromTile && !VpnRuntime.isGeneration(tileGeneration)) { stopSelf(startId); return START_NOT_STICKY }
        if (next == null && (!getSystemService(UserManager::class.java).isUserUnlocked ||
            !(if (fromTile) QuickSettingsProfiles.exists(this) else RuntimeProfileStore(this).exists()) ||
            !runCatching { prepare(this) == null }.getOrDefault(false))) {
            VpnRuntime.publish("disconnected", "VPN restart is unavailable. Open Raah to reconnect.")
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (next != null) { VpnRuntime.pending = null; request = next; runtimeGeneration = next.generation }
        try {
            showForeground("Starting VPN tunnel…")
        } catch (_: Exception) {
            val token = VpnRuntime.cancel()
            runtimeGeneration = token
            reportStartupFailure(token, "Could not show the VPN service notification.")
            return if (tunnel != null) START_STICKY else START_NOT_STICKY
        }
        if (next != null) {
            startConnection(next)
        } else {
            val token = if (fromTile) tileGeneration else VpnRuntime.beginRestoration()
            runtimeGeneration = token
            restorationQueued = true
            armStartupTimeout(token)
            worker.execute {
                try {
                    val stored = (if (fromTile) QuickSettingsProfiles.load(this) else RuntimeProfileStore(this).load()) ?: error("No encrypted restart profile")
                    val restored = VpnRuntime.finishRestoration(token, stored, externalStart = fromTile)
                    if (restored != null) { request = restored; connect(restored) } else finishStop(token)
                } catch (_: Exception) {
                    if (VpnRuntime.isGeneration(token)) {
                        runCatching { RuntimeProfileStore(this).clear() }
                        if (fromTile) runCatching { QuickSettingsProfiles.clear(this) }
                        VpnRuntime.publishIfGeneration(token, "error", "Could not restore the saved VPN profile.")
                    }
                    finishStop(token)
                } finally { restorationQueued = false }
            }
        }
        return START_STICKY
    }

    fun retryRetained(next: VpnRuntime.Request): Boolean {
        if (instance !== this || !foreground || server != null || tunnel == null || !VpnRuntime.isCurrent(next) ||
            !runCatching { prepare(this) == null }.getOrDefault(false)) return false
        VpnRuntime.pending = null
        request = next
        runtimeGeneration = next.generation
        runCatching { showForeground("Retrying VPN tunnel…") }
        startConnection(next)
        return true
    }

    private fun startConnection(next: VpnRuntime.Request) {
        armStartupTimeout(next.generation)
        worker.execute { connect(next) }
    }

    fun replaceActive(config: String, mode: String, packages: List<String>): Boolean {
        val active = request ?: return false
        if (instance !== this || !foreground || server == null || tunnel == null ||
            active.mode != mode || (mode != "all" && active.packages.toSet() != packages.toSet()) ||
            !runCatching { prepare(this) == null }.getOrDefault(false)) return false
        val previousStatus = VpnRuntime.status()
        val next = VpnRuntime.beginReplacement(active, config, mode, packages) ?: return false
        request = next
        runtimeGeneration = next.generation
        armStartupTimeout(next.generation)
        worker.execute { connect(next, active, previousStatus) }
        return true
    }

    private fun armStartupTimeout(token: Long) {
        startupTimeout?.let { main.removeCallbacks(it) }
        startupTimeout = Runnable {
            val timedOut = VpnRuntime.cancelStartupIfConnecting(token) ?: return@Runnable
            runtimeGeneration = timedOut
            interruptCore()
            worker.execute {
                closeCore(keepTunnel = true)
                reportStartupFailure(timedOut, "VPN startup timed out. Check your network and configuration.")
            }
        }.also { main.postDelayed(it, 45_000) }
    }

    private fun connect(next: VpnRuntime.Request, previous: VpnRuntime.Request? = null,
        previousStatus: Map<String, Any> = emptyMap()) {
        if (!VpnRuntime.isCurrent(next)) return
        var previousCoreActive = previous != null
        fun fail(message: String) {
            if (previousCoreActive && previous != null && VpnRuntime.isCurrent(next)) {
                request = VpnRuntime.Request(next.generation, previous.config, previous.mode, previous.packages,
                    previous.externalStart, previous.rememberForTile, previous.tileRevision)
                latencySession = latencySession?.let {
                    LatencyProbe.Session(next.generation, it.port, it.secret, it.target)
                }
                if (VpnRuntime.publishReplacementRejection(next, previousStatus, message)) return
            }
            closeCore(keepTunnel = true)
            reportStartupFailure(next.generation, message)
        }
        var failure = "Could not initialize the VPN engine."
        try {
            if (previous == null) closeCore(keepTunnel = true)
            CoreSetup.ensure(this)
            failure = "The VPN configuration is invalid or unsupported."
            val protectedConfig = CoreSetup.withProtectedSockets(next.config)
            Libbox.checkConfig(protectedConfig)
            // Latency instrumentation is optional: never reject an otherwise valid VPN profile.
            val prepared = runCatching {
                LatencyProbe.prepare(protectedConfig, next.generation).also { Libbox.checkConfig(it.first) }
            }.getOrNull()
            val coreConfig = prepared?.first ?: protectedConfig
            var probeSession = prepared?.second
            if (previous != null) {
                if (!VpnRuntime.isCurrent(next)) return
                // Android owns the original descriptor while libbox owns its duplicate.
                previousCoreActive = false
                closeCore(keepTunnel = true)
            } else {
                failure = "Could not save the encrypted restart profile."
                if (!VpnRuntime.storeIfCurrent(this, next)) return
            }
            if (!VpnRuntime.isCurrent(next)) return
            failure = "Could not start the VPN tunnel. Check your network and configuration."
            val core = Libbox.newCommandServer(this, this)
            server = core
            check(VpnRuntime.isCurrent(next)) { "Cancelled" }
            core.start()
            fun startCore(config: String) {
                check(VpnRuntime.isCurrent(next)) { "Cancelled" }
                val previousTunnel = tunnel
                core.startOrReloadService(config, OverrideOptions().apply {
                    autoRedirect = false
                    if (next.mode == "include") includePackage = Strings(next.packages.iterator())
                    if (next.mode == "exclude") excludePackage = Strings(next.packages.iterator())
                })
                check(tunnel != null && tunnel !== previousTunnel) { "TUN descriptor missing" }
            }
            try {
                startCore(coreConfig)
            } catch (error: Exception) {
                if (prepared == null || !VpnRuntime.isCurrent(next)) throw error
                // A loopback port can be claimed between allocation and core startup.
                // Retry the original profile without the optional controller in that case.
                probeSession = null
                core.closeService()
                startCore(protectedConfig)
            }
            if (previous != null) {
                failure = "Could not save the encrypted restart profile."
                if (!VpnRuntime.storeIfCurrent(this, next)) return
            }
            latencySession = probeSession
            if (!VpnRuntime.isCurrent(next)) {
                closeCore(keepTunnel = true)
                return
            }
            showForeground("VPN tunnel active")
            if (!VpnRuntime.publishIfCurrent(next, "connected", "VPN tunnel active. Test HTTPS to verify internet access.", System.currentTimeMillis())) {
                closeCore(keepTunnel = true)
            } else if (next.rememberForTile) {
                QuickSettingsProfiles.remember(this, next)
                RaahVpnTileService.requestUpdate(this)
            }
        } catch (_: Exception) {
            // Native errors may contain server credentials. Only fixed messages cross the bridge.
            fail(failure)
        } catch (_: LinkageError) {
            fail("The VPN engine is unavailable or incompatible.")
        }
    }

    private fun reportStartupFailure(token: Long, message: String) {
        val trafficBlocked = tunnel != null
        if (!VpnRuntime.publishStartupFailure(token, message, trafficBlocked)) return
        if (trafficBlocked) {
            main.post {
                if (VpnRuntime.isGeneration(token)) {
                    runCatching { showForeground("VPN failed. Captured traffic is blocked.", trafficBlocked = true) }
                }
            }
        } else finishStop(token)
    }

    fun disconnect(error: String? = null) {
        val stopGeneration = VpnRuntime.cancel()
        val cleanupFailed = runCatching { RuntimeProfileStore(this).clear() }.isFailure
        val finalError = error ?: if (cleanupFailed) "Could not remove the saved restart profile." else null
        VpnRuntime.publishIfGeneration(stopGeneration, "disconnecting", "Stopping VPN tunnel…")
        interruptCore()
        runCatching {
            worker.execute {
                closeCore()
                VpnRuntime.publishIfGeneration(stopGeneration, if (finalError == null) "disconnected" else "error", finalError)
                finishStop(stopGeneration)
            }
        }
    }

    private fun interruptCore() {
        // CloseService cancels in-progress handshakes before waiting on Go's lifecycle lock.
        server?.let { core ->
            Thread({ runCatching { core.closeService() } }, "raah-vpn-cancel").start()
        }
    }

    private fun closeCore(keepTunnel: Boolean = false) {
        latencySession = null
        val core = server
        server = null
        runCatching { core?.closeService() }
        runCatching { core?.close() }
        if (!keepTunnel) closeTunnel()
        closeDefaultInterfaceMonitor(null)
    }

    private fun closeTunnel() {
        val descriptor = tunnel
        tunnel = null
        runCatching { descriptor?.close() }
    }

    private fun finishStop(expectedGeneration: Long) {
        main.post {
            if (!VpnRuntime.isGeneration(expectedGeneration)) return@post
            startupTimeout?.let { main.removeCallbacks(it) }
            startupTimeout = null
            if (foreground) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                foreground = false
            }
            stopSelf()
        }
    }

    override fun onRevoke() {
        disconnect("Android revoked VPN permission.")
        super.onRevoke()
    }

    override fun onDestroy() {
        if (instance === this) {
            instance = null
            RaahVpnTileService.requestUpdate(this)
        }
        val destroyedGeneration = runtimeGeneration?.let { VpnRuntime.cancelIfGeneration(it) }
        startupTimeout?.let { main.removeCallbacks(it) }
        startupTimeout = null
        interruptCore()
        worker.execute {
            closeCore()
            if (destroyedGeneration != null) {
                val status = VpnRuntime.status()
                if (status["trafficBlocked"] == true) {
                    VpnRuntime.publishStartupFailure(destroyedGeneration,
                        "Android ended the VPN service. Check your system VPN protection settings.", trafficBlocked = false)
                } else if (status["state"] != "error") {
                    VpnRuntime.publishIfGeneration(destroyedGeneration, "disconnected")
                }
            }
        }
        worker.shutdown()
        super.onDestroy()
    }

    private fun showForeground(text: String, trafficBlocked: Boolean = false) {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), flags)
        val stop = PendingIntent.getService(this, 1, Intent(this, RaahVpnService::class.java).setAction(ACTION_STOP), flags)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) AndroidNotification.Builder(this, CHANNEL)
        else @Suppress("DEPRECATION") AndroidNotification.Builder(this)
        val notification = builder
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentTitle("Raah VPN")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setCategory(AndroidNotification.CATEGORY_SERVICE)
            .addAction(AndroidNotification.Action.Builder(null, if (trafficBlocked) "Release network" else "Disconnect", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else startForeground(NOTIFICATION, notification)
        foreground = true
    }

    override fun openTun(options: TunOptions): Int {
        val active = request ?: error("No request")
        check(VpnRuntime.isCurrent(active)) { "Cancelled" }
        check(prepare(this) == null) { "VPN permission missing" }
        val builder = Builder().setSession("Raah VPN").setMtu(options.mtu)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        val ipv4 = options.inet4Address
        while (ipv4.hasNext()) ipv4.next().also { builder.addAddress(it.address(), it.prefix()) }
        val ipv6 = options.inet6Address
        while (ipv6.hasNext()) ipv6.next().also { builder.addAddress(it.address(), it.prefix()) }
        check(options.autoRoute) { "Full tunnel requires auto_route" }
        if (options.dnsMode?.value != Libbox.DNSModeDisabled) {
            val dns = options.dnsServerAddress
            // With no VPN DNS servers, Android can inherit the physical network's resolver.
            check(dns.hasNext()) { "VPN DNS server missing" }
            while (dns.hasNext()) builder.addDnsServer(dns.next())
        }
        // Core computes non-overlapping ranges, including excluded subnets, for every API level.
        val routes4 = options.inet4RouteRange
        while (routes4.hasNext()) routes4.next().also { builder.addRoute(it.address(), it.prefix()) }
        val routes6 = options.inet6RouteRange
        while (routes6.hasNext()) routes6.next().also { builder.addRoute(it.address(), it.prefix()) }
        when (active.mode) {
            "include" -> {
                check(active.packages.isNotEmpty()) { "Empty include set" }
                active.packages.forEach { builder.addAllowedApplication(it) }
            }
            "exclude" -> active.packages.forEach { builder.addDisallowedApplication(it) }
        }
        // No allowBypass()/allowFamily(): an unconfigured IP family remains blocked by Android.
        check(VpnRuntime.isCurrent(active)) { "Cancelled" }
        val descriptor = builder.establish() ?: error("VPN revoked")
        val previous = tunnel
        tunnel = descriptor
        runCatching { previous?.close() }
        updateDefaultInterface()
        return descriptor.fd
    }

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true
    override fun autoDetectInterfaceControl(fd: Int) {
        check(protect(fd)) { "Outbound socket protection failed" }
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { updateDefaultInterface() }
        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) { updateDefaultInterface() }
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) { updateDefaultInterface() }
        override fun onLost(network: Network) { updateDefaultInterface(network) }
    }

    @Synchronized override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        interfaceListener = listener
        if (!monitorRegistered) {
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build()
            connectivity.registerNetworkCallback(request, networkCallback)
            monitorRegistered = true
        }
        updateDefaultInterface()
    }

    @Synchronized override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
        interfaceListener = null
        if (monitorRegistered) {
            runCatching { connectivity.unregisterNetworkCallback(networkCallback) }
            monitorRegistered = false
        }
    }

    private fun updateDefaultInterface(exclude: Network? = null) {
        val preferred = connectivity.physicalNetwork(exclude)
        val properties = preferred?.let { connectivity.getLinkProperties(it) }
        val name = properties?.interfaceName
        val netInterface = runCatching { name?.let { NetworkInterface.getByName(it) } }.getOrNull()
        if (preferred != null && name != null && netInterface != null) {
            val caps = connectivity.getNetworkCapabilities(preferred)
            setUnderlyingNetworks(arrayOf(preferred))
            interfaceListener?.updateDefaultInterface(
                name, netInterface.index,
                caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) != true, false,
            )
        } else {
            setUnderlyingNetworks(null)
            interfaceListener?.updateDefaultInterface("", -1, false, false)
        }
    }

    override fun getInterfaces(): NetworkInterfaceIterator {
        val entries = connectivity.allNetworks.mapNotNull { network ->
            val properties = connectivity.getLinkProperties(network) ?: return@mapNotNull null
            val capabilities = connectivity.getNetworkCapabilities(network) ?: return@mapNotNull null
            val name = properties.interfaceName ?: return@mapNotNull null
            val native = runCatching { NetworkInterface.getByName(name) }.getOrNull() ?: return@mapNotNull null
            BoxNetworkInterface().apply {
                this.name = name
                index = native.index
                mtu = runCatching { native.mtu }.getOrDefault(1500)
                addresses = Strings(native.interfaceAddresses.mapNotNull { address ->
                    address.address.hostAddress?.substringBefore('%')?.let { "$it/${address.networkPrefixLength}" }
                }.iterator())
                dnsServer = Strings(properties.dnsServers.mapNotNull { it.hostAddress }.iterator())
                gateway = Strings(properties.routes.filter { it.isDefaultRoute }.mapNotNull { it.gateway?.hostAddress }.iterator())
                type = when {
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> Libbox.InterfaceTypeWIFI
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> Libbox.InterfaceTypeCellular
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> Libbox.InterfaceTypeEthernet
                    else -> Libbox.InterfaceTypeOther
                }
                var mask = if (native.isUp) OsConstants.IFF_UP or OsConstants.IFF_RUNNING else 0
                if (native.isLoopback) mask = mask or OsConstants.IFF_LOOPBACK
                if (native.isPointToPoint) mask = mask or OsConstants.IFF_POINTOPOINT
                if (native.supportsMulticast()) mask = mask or OsConstants.IFF_MULTICAST
                flags = mask
                metered = !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            }
        }.distinctBy { it.index }
        return object : NetworkInterfaceIterator {
            private val iterator = entries.iterator()
            override fun hasNext(): Boolean = iterator.hasNext()
            override fun next(): BoxNetworkInterface = iterator.next()
        }
    }

    override fun findConnectionOwner(ipProtocol: Int, sourceAddress: String, sourcePort: Int, destinationAddress: String, destinationPort: Int): ConnectionOwner {
        val owner = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val uid = connectivity.getConnectionOwnerUid(ipProtocol,
                InetSocketAddress(sourceAddress, sourcePort), InetSocketAddress(destinationAddress, destinationPort))
            check(uid != Process.INVALID_UID) { "Owner not available" }
            ConnectionOwner().apply { userId = uid }
        } else Libbox.findConnectionOwner(ipProtocol, sourceAddress, sourcePort, destinationAddress, destinationPort)
        val packages = packageManager.getPackagesForUid(owner.userId)?.toList().orEmpty()
        owner.userName = packages.firstOrNull() ?: ""
        owner.setAndroidPackageNames(Strings(packages.iterator()))
        return owner
    }

    override fun localDNSTransport(): LocalDNSTransport = networkDns
    override fun underNetworkExtension(): Boolean = false
    override fun includeAllNetworks(): Boolean = false
    override fun readWIFIState(): WIFIState? = null
    override fun clearDNSCache() {}
    override fun registerMyInterface(name: String?) {}
    override fun startNeighborMonitor(listener: NeighborUpdateListener?) {}
    override fun closeNeighborMonitor(listener: NeighborUpdateListener?) {}
    override fun sendNotification(notification: Notification?) {
        notification ?: return
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) AndroidNotification.Builder(this, CHANNEL)
        else @Suppress("DEPRECATION") AndroidNotification.Builder(this)
        builder.setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentTitle(notification.title)
            .setContentText(notification.body)
            .setStyle(AndroidNotification.BigTextStyle().bigText(notification.body))
            .setAutoCancel(true)
        val url = Uri.parse(notification.openURL)
        if (url.scheme == "https") {
            builder.setContentIntent(PendingIntent.getActivity(this, notification.typeID,
                Intent(Intent.ACTION_VIEW, url), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        getSystemService(NotificationManager::class.java).notify(notification.identifier, notification.typeID, builder.build())
    }
    override fun cancelNotification(identifier: String?, typeID: Int) {
        getSystemService(NotificationManager::class.java).cancel(identifier, typeID)
    }
    override fun usePlatformShell(): Boolean = false
    override fun checkPlatformShell(): Unit = error("Platform shell is unavailable")
    override fun openShellSession(user: PlatformUser?, command: String?, environ: StringIterator?, term: String?, rows: Int, cols: Int): ShellSession = error("Platform shell is unavailable")
    override fun lookupUser(username: String?): PlatformUser = error("Platform users are unavailable")
    override fun lookupSFTPServer(): String = error("SFTP server is unavailable")
    override fun readSystemSSHHostKey(): String = error("System SSH keys are unavailable")
    override fun tailscaleHostname(): String = "raah-android"
    override fun usePlatformBridge(): Boolean = false
    override fun createBridge(options: BridgeOptions?): BridgeSession = error("Platform bridge is unavailable")
    override fun serviceStop() { disconnect() }
    override fun serviceReload(): Unit = error("Use the application to reconnect")
    override fun getSystemProxyStatus(): SystemProxyStatus = SystemProxyStatus().apply { available = false; enabled = false }
    override fun setSystemProxyEnabled(enabled: Boolean): Unit = error("System proxy is unavailable")
    override fun triggerNativeCrash(): Unit = error("Native crash requests are disabled")
    override fun writeDebugMessage(message: String?) {}
    override fun connectSSHAgent(): Int = error("SSH agent is unavailable")

    private class Strings(input: Iterator<String>) : StringIterator {
        private val values = input.asSequence().toList()
        private var index = 0
        override fun hasNext(): Boolean = index < values.size
        override fun next(): String = if (hasNext()) values[index++] else ""
        override fun len(): Int = values.size - index
    }
}
