package dev.raah.raah
import android.content.Context
import android.content.Intent
object QuickSettingsActions {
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
