package dev.raah.raah
enum class QuickSettingsMode { ACTIVE, INACTIVE, UNAVAILABLE }
class QuickSettingsState(val mode: QuickSettingsMode, val subtitle: String)
object QuickSettingsTileState {
    fun fromRuntime(state: String, serviceAlive: Boolean, hasProfile: Boolean, hasPermission: Boolean = true,
        trafficBlocked: Boolean = false): QuickSettingsState = when {
        state == "connected" -> QuickSettingsState(QuickSettingsMode.ACTIVE, "Connected")
        state == "connecting" -> QuickSettingsState(QuickSettingsMode.ACTIVE, "Connecting…")
        trafficBlocked -> QuickSettingsState(QuickSettingsMode.ACTIVE, "Traffic blocked · Tap to release")
        state == "disconnecting" || serviceAlive -> QuickSettingsState(QuickSettingsMode.UNAVAILABLE, "Stopping…")
        hasProfile && hasPermission -> QuickSettingsState(QuickSettingsMode.INACTIVE, "Tap to connect")
        else -> QuickSettingsState(QuickSettingsMode.INACTIVE, "Set up in Raah")
    }
}
