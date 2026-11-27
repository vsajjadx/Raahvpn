package dev.raah.raah

import android.system.Os
import java.io.File

/** Pinned libbox 1.14.4 uses this exact path for config/crash-report snapshots. */
object CorePrivacy {
    fun prepare(base: File) {
        check(base.isDirectory || base.mkdirs())
        val snapshot = File(base, "configuration.json")
        if (snapshot.isFile) check(snapshot.delete())
        // libbox's os.WriteFile/readFile fail on this directory, so config is never dumped.
        check(snapshot.isDirectory || snapshot.mkdir())
        for (name in listOf("crash_reports", "oom_reports", "oom_draft", "power_reports", "power_draft")) {
            File(base, name).takeIf { it.exists() }?.let { check(it.deleteRecursively()) }
        }
        for (name in listOf("CrashReport-raah.log", "CrashReport-raah.log.old")) {
            val file = File(base, name)
            if (file.exists()) check(file.delete())
            file.delete() // Also removes dangling legacy symlinks, whose exists() is false.
            Os.symlink("/dev/null", file.absolutePath)
        }
    }
}
