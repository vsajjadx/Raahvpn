package dev.raah.raah

import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

object ProtectionStatus {
    private val main = Handler(Looper.getMainLooper())
    private val sequence = AtomicInteger()
    private val callbacks = ConcurrentHashMap<Int, (Map<String, Any?>) -> Unit>()

    fun snapshot(context: Context, vpn: VpnService? = RaahVpnService.instance): Map<String, Any?> {
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && vpn != null) {
            runCatching { vpn.isAlwaysOn to vpn.isLockdownEnabled }.getOrNull()
        } else null
        return mapOf(
            "androidNative" to true,
            "supportsAlwaysOn" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N),
            "statusAvailable" to (flags != null),
            "alwaysOnEnabled" to flags?.first,
            "lockdownEnabled" to flags?.second,
            "restartProfileStored" to RuntimeProfileStore(context).exists(),
            "canToggle" to false,
            "requiresUserAction" to true,
            "configSnapshotsDisabled" to true,
            "runtimeEncryption" to "AndroidKeyStore AES-256-GCM",
        )
    }

    /** A brief service supplies an attached VpnService context without opening a TUN. */
    fun request(context: Context, complete: (Map<String, Any?>) -> Unit): Int {
        val current = RaahVpnService.instance
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || current != null) {
            complete(snapshot(context, current))
            return -1
        }
        val id = sequence.incrementAndGet()
        callbacks[id] = complete
        main.postDelayed({ callbacks.remove(id)?.invoke(snapshot(context, null)) }, 5_000)
        try { context.startService(Intent(context, ProtectionProbeService::class.java).putExtra("request", id)) }
        catch (_: Exception) { callbacks.remove(id)?.invoke(snapshot(context, null)) }
        return id
    }

    fun complete(context: Context, vpn: VpnService, id: Int) {
        callbacks.remove(id)?.invoke(snapshot(context, vpn))
    }
    fun cancel(id: Int) { callbacks.remove(id) }
}

class ProtectionProbeService : VpnService() {
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ProtectionStatus.complete(this, this, intent?.getIntExtra("request", -1) ?: -1)
        stopSelf(startId)
        return Service.START_NOT_STICKY
    }
}
