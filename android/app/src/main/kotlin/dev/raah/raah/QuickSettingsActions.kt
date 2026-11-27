package dev.raah.raah
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
/** One-use launch tokens authenticate the exported Activity action; no VPN secrets enter intents. */
object QuickSettingsActions {
    const val ACTION_CONNECT = "dev.raah.vpn.QUICK_SETTINGS_CONNECT"
    private const val EXTRA_TOKEN = "dev.raah.vpn.TILE_LAUNCH_TOKEN"
    private val launches = ConcurrentHashMap<String, Long>()
    fun activityIntent(context: Context, connect: Boolean): Intent {
        val intent = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (connect) {
            val now = SystemClock.elapsedRealtime()
            launches.entries.removeIf { it.value < now }
            val token = UUID.randomUUID().toString()
            launches[token] = now + 60_000L
            intent.action = ACTION_CONNECT
            intent.putExtra(EXTRA_TOKEN, token)
        }
        return intent
    }
    fun consumeActivityIntent(intent: Intent): Boolean {
        if (intent.action != ACTION_CONNECT) return false
        val expires = launches.remove(intent.getStringExtra(EXTRA_TOKEN) ?: return false) ?: return false
        return expires >= SystemClock.elapsedRealtime()
    }
    fun serviceIntent(context: Context, generation: Long): Intent = Intent(context, RaahVpnService::class.java)
        .setAction(RaahVpnService.ACTION_TILE_CONNECT).putExtra(RaahVpnService.EXTRA_TILE_GENERATION, generation)
    fun stop(context: Context) {
        val service = RaahVpnService.instance
        if (service != null) service.disconnect()
        else {
            VpnRuntime.cancel()
            if (runCatching { RuntimeProfileStore(context).clear() }.isSuccess) VpnRuntime.publish("disconnected")
            else VpnRuntime.publish("error", "Could not remove the saved restart profile.")
        }
    }
}
