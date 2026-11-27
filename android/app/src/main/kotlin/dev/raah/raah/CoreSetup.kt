package dev.raah.raah

import android.content.Context
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.SetupOptions
import java.io.File

/** libbox Setup changes process-wide paths: initialize exactly once for all cores. */
object CoreSetup {
    /** Enables the core gate that invokes Android VpnService.protect for outbound sockets.
     * Applies to old encrypted restart profiles as well as new Dart-generated profiles.
     */
    fun withProtectedSockets(config: String): String {
        val root = org.json.JSONObject(config)
        val route = root.optJSONObject("route") ?: org.json.JSONObject()
        route.put("auto_detect_interface", true)
        root.put("route", route)
        return root.toString()
    }

    private var initialized = false
    @Synchronized fun ensure(context: Context) {
        if (initialized) return
        check(Libbox.version().removePrefix("v") == "1.14.4")
        val base = File(context.noBackupFilesDir, "vpn-core").apply { mkdirs() }
        val temporary = File(context.cacheDir, "vpn-core").apply { mkdirs() }
        CorePrivacy.prepare(base)
        @Suppress("DEPRECATION")
        val packageInfo = context.packageManager.getPackageInfo(context.packageName, 0)
        val versionName = packageInfo.versionName ?: "0.1.0"
        Libbox.setup(SetupOptions().apply {
            basePath = base.absolutePath
            workingPath = base.absolutePath
            tempPath = temporary.absolutePath
            fixAndroidStack = true
            logMaxLines = 100
            crashReportSource = "raah"
            appVersion = versionName
            appMarketingVersion = versionName
            oomKillerDisabled = true
            powerReportEnabled = false
        })
        Libbox.setBundledTorPath(File(context.applicationInfo.nativeLibraryDir, "libtor.so").absolutePath)
        initialized = true
    }
}
