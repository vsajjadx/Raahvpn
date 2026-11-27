package dev.raah.raah
enum class QuickSettingsMode { ACTIVE, INACTIVE, UNAVAILABLE }
class QuickSettingsState(val mode: QuickSettingsMode, val subtitle: String)
object QuickSettingsTileState {
    fun fromRuntime(state: String, serviceAlive: Boolean, hasProfile: Boolean): QuickSettingsState = when {
        state == "connected" -> QuickSettingsState(QuickSettingsMode.ACTIVE, "Connected")
        state == "connecting" -> QuickSettingsState(QuickSettingsMode.ACTIVE, "Connecting…")
        state == "disconnecting" || serviceAlive -> QuickSettingsState(QuickSettingsMode.UNAVAILABLE, "Stopping…")
        hasProfile -> QuickSettingsState(QuickSettingsMode.INACTIVE, "Last used profile")
        else -> QuickSettingsState(QuickSettingsMode.INACTIVE, "Set up in Raah")
    }
}
