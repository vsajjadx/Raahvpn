package dev.raah.raah

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager

/** Credential-protected keys become available only after the first unlock. */
class VpnBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action !in setOf(Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED)) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            !context.getSystemService(UserManager::class.java).isUserUnlocked || !RuntimeProfileStore(context).exists()) return
        // The service checks the actual always-on flag before restoring a tunnel.
        runCatching {
            context.startForegroundService(Intent(context, RaahVpnService::class.java).setAction(RaahVpnService.ACTION_BOOT_RESTORE))
        }
    }
}
