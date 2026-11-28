package dev.raah.raah
import android.content.ComponentName
import android.content.Context
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

class RaahVpnTileService : TileService() {
    companion object {
        fun requestUpdate(context: Context) {
            runCatching { requestListeningState(context.applicationContext, ComponentName(context, RaahVpnTileService::class.java)) }
        }
    }
    private val listener: (Map<String, Any>) -> Unit = { updateTile() }
    override fun onCreate() { super.onCreate(); VpnRuntime.initialize(applicationContext) }
    override fun onStartListening() { super.onStartListening(); VpnRuntime.addListener(listener); updateTile() }
    override fun onStopListening() { VpnRuntime.removeListener(listener); super.onStopListening() }
    override fun onDestroy() { VpnRuntime.removeListener(listener); super.onDestroy() }
    override fun onClick() { super.onClick(); if (isLocked) unlockAndRun { toggle() } else toggle() }
    private fun toggle() {
        val status = VpnRuntime.status()
        val state = status["state"] as? String ?: "disconnected"
        if (state == "connecting" || state == "connected" || status["trafficBlocked"] == true) {
            QuickSettingsActions.stop(applicationContext)
            return
        }
        if (state == "disconnecting" || RaahVpnService.instance != null) { updateTile(); return }
        if (!hasProfile() || !hasVpnPermission()) { updateTile(); return }
        val token = VpnRuntime.beginRestoration(externalStart = true)
        try {
            val intent = QuickSettingsActions.serviceIntent(this, token)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
        }
        catch (_: Exception) {
            VpnRuntime.cancelIfGeneration(token)?.let {
                VpnRuntime.publishIfGeneration(it, "error", "Could not start VPN from Quick Settings.")
            }
        }
    }
    private fun hasProfile() = runCatching { QuickSettingsProfiles.exists(this) }.getOrDefault(false)
    private fun hasVpnPermission() = runCatching { VpnService.prepare(this) == null }.getOrDefault(false)

    private fun updateTile() {
        val tile = qsTile ?: return
        val status = VpnRuntime.status()
        val state = status["state"] as? String ?: "disconnected"
        val busy = state in setOf("connecting", "connected", "disconnecting") || RaahVpnService.instance != null
        val profile = !busy && hasProfile()
        val display = QuickSettingsTileState.fromRuntime(
            state, RaahVpnService.instance != null, profile, hasPermission = !profile || hasVpnPermission(),
            trafficBlocked = status["trafficBlocked"] == true,
        )
        tile.label = getString(R.string.quick_settings_tile_label)
        tile.icon = Icon.createWithResource(this, R.drawable.ic_vpn_tile)
        tile.state = when (display.mode) {
            QuickSettingsMode.ACTIVE -> Tile.STATE_ACTIVE
            QuickSettingsMode.INACTIVE -> Tile.STATE_INACTIVE
            QuickSettingsMode.UNAVAILABLE -> Tile.STATE_UNAVAILABLE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) tile.subtitle = display.subtitle
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) tile.stateDescription = display.subtitle
        tile.updateTile()
    }
}
