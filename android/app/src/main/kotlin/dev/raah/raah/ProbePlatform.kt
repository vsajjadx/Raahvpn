package dev.raah.raah

import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.OsConstants
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterface as BoxNetworkInterface
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.Notification
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.net.NetworkInterface

import android.content.Context

/** A short-lived core has its own physical interface snapshot; never installs a TUN. */
class ProbePlatform(context: Context) : PlatformInterface, CommandServerHandler {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val physical = connectivity.allNetworks.filter { network ->
        val caps = connectivity.getNetworkCapabilities(network)
        caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) == true &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }.let { networks ->
        networks.firstOrNull { it == connectivity.activeNetwork }
            ?: networks.firstOrNull { connectivity.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true }
            ?: networks.firstOrNull() ?: error("No physical network")
    }

    override fun openTun(options: TunOptions): Int = error("A latency test cannot create a VPN")
    override fun usePlatformAutoDetectInterfaceControl() = true
    override fun autoDetectInterfaceControl(fd: Int) {
        RaahVpnService.instance?.let { check(it.protect(fd)) }
        // Dup owns only the duplicate FD; binding applies to the shared socket.
        ParcelFileDescriptor.fromFd(fd).use { physical.bindSocket(it.fileDescriptor) }
    }
    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        val name = connectivity.getLinkProperties(physical)?.interfaceName ?: error("No interface")
        val network = NetworkInterface.getByName(name) ?: error("No interface")
        val caps = connectivity.getNetworkCapabilities(physical)
        listener.updateDefaultInterface(name, network.index,
            caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) != true, false)
    }
    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {}
    override fun getInterfaces() = interfaces()
    override fun findConnectionOwner(ipProtocol: Int, sourceAddress: String, sourcePort: Int, destinationAddress: String, destinationPort: Int): ConnectionOwner = error("Process routing unavailable in probe")
    override fun sendNotification(notification: Notification?) {}
    override fun cancelNotification(identifier: String?, typeID: Int) {}
    fun interfaces(): NetworkInterfaceIterator {
        val entries = listOf(physical).mapNotNull { network ->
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

    override fun localDNSTransport(): LocalDNSTransport? = null
    override fun underNetworkExtension(): Boolean = false
    override fun includeAllNetworks(): Boolean = false
    override fun readWIFIState(): WIFIState? = null
    override fun clearDNSCache() {}
    override fun registerMyInterface(name: String?) {}
    override fun startNeighborMonitor(listener: NeighborUpdateListener?) {}
    override fun closeNeighborMonitor(listener: NeighborUpdateListener?) {}
    override fun usePlatformShell(): Boolean = false
    override fun checkPlatformShell(): Unit = error("Platform shell is unavailable")
    override fun openShellSession(user: PlatformUser?, command: String?, environ: StringIterator?, term: String?, rows: Int, cols: Int): ShellSession = error("Platform shell is unavailable")
    override fun lookupUser(username: String?): PlatformUser = error("Platform users are unavailable")
    override fun lookupSFTPServer(): String = error("SFTP server is unavailable")
    override fun readSystemSSHHostKey(): String = error("System SSH keys are unavailable")
    override fun tailscaleHostname(): String = "raah-probe"
    override fun usePlatformBridge(): Boolean = false
    override fun createBridge(options: BridgeOptions?): BridgeSession = error("Platform bridge is unavailable")
    override fun serviceStop() {}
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
