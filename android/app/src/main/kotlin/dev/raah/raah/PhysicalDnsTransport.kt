package dev.raah.raah

import android.net.ConnectivityManager
import android.net.DnsResolver
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.CancellationSignal
import io.nekohasekai.libbox.ExchangeContext
import io.nekohasekai.libbox.LocalDNSTransport
import java.net.Inet4Address
import java.net.Inet6Address
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

internal fun ConnectivityManager.physicalNetwork(exclude: Network? = null): Network? {
    val networks = allNetworks.filter { network ->
        val capabilities = getNetworkCapabilities(network)
        network != exclude && capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) == true &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }
    val active = activeNetwork
    return networks.firstOrNull { it == active } ?: networks.firstOrNull {
        getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
    } ?: networks.firstOrNull()
}

/** Resolve through Android's selected physical network, including its Private DNS settings. */
internal class PhysicalDnsTransport(private val network: () -> Network?) : LocalDNSTransport {
    override fun raw() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    override fun lookup(ctx: ExchangeContext, family: String, domain: String) {
        val physical = network() ?: error("No physical network for DNS")
        val addresses = physical.getAllByName(domain).filter {
            when (family) {
                "ip4" -> it is Inet4Address
                "ip6" -> it is Inet6Address
                else -> true
            }
        }
        ctx.success(addresses.mapNotNull { it.hostAddress }.joinToString("\n"))
    }

    override fun exchange(ctx: ExchangeContext, message: ByteArray) {
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
        val physical = network() ?: error("No physical network for DNS")
        val signal = CancellationSignal()
        val reply = CompletableFuture<Pair<ByteArray, Int>>()
        ctx.onCancel {
            reply.cancel(false)
            signal.cancel()
        }
        try {
            DnsResolver.getInstance().rawQuery(
                physical, message, DnsResolver.FLAG_NO_RETRY, { it.run() }, signal,
                object : DnsResolver.Callback<ByteArray> {
                    override fun onAnswer(answer: ByteArray, rcode: Int) {
                        reply.complete(answer to rcode)
                    }

                    override fun onError(error: DnsResolver.DnsException) {
                        reply.completeExceptionally(error)
                    }
                },
            )
            val (answer, rcode) = reply.get(4, TimeUnit.SECONDS)
            if (rcode == 0) ctx.rawSuccess(answer) else ctx.errorCode(rcode)
        } finally {
            signal.cancel()
        }
    }
}
