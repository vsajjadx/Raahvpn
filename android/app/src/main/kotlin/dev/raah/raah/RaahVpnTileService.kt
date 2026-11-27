package dev.raah.raah
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import java.util.concurrent.atomic.AtomicInteger

class RaahVpnTileService : TileService() {
    companion object {
        private val launchSequence = AtomicInteger(8200)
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
        val state = VpnRuntime.status()["state"] as? String ?: "disconnected"
        if (state == "connecting" || state == "connected") { QuickSettingsActions.stop(applicationContext); return }
        if (state == "disconnecting" || RaahVpnService.instance != null) { updateTile(); return }
        if (!runCatching { QuickSettingsProfiles.exists(this) }.getOrDefault(false)) { openApp(false); return }
        if (!runCatching { VpnService.prepare(this) == null }.getOrDefault(false)) { openApp(true); return }
        val token = VpnRuntime.beginRestoration(externalStart = true)
        try {
            val intent = QuickSettingsActions.serviceIntent(this, token)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
        }
        catch (_: Exception) {
            if (VpnRuntime.isGeneration(token)) { VpnRuntime.cancel(); VpnRuntime.publish("disconnected") }
            openApp(true)
        }
    }
    private fun openApp(connect: Boolean) {
        val intent = QuickSettingsActions.activityIntent(this, connect)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(PendingIntent.getActivity(this, launchSequence.incrementAndGet(), intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else { @Suppress("DEPRECATION") startActivityAndCollapse(intent) }
    }
    private fun updateTile() {
        val tile = qsTile ?: return
        val state = VpnRuntime.status()["state"] as? String ?: "disconnected"
        val busy = state in setOf("connecting", "connected", "disconnecting") || RaahVpnService.instance != null
        val profile = !busy && runCatching { QuickSettingsProfiles.exists(this) }.getOrDefault(false)
        val display = QuickSettingsTileState.fromRuntime(state, RaahVpnService.instance != null, profile)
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
