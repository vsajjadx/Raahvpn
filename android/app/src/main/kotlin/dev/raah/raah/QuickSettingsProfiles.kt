package dev.raah.raah
import android.content.Context
import android.os.UserManager
import java.util.concurrent.atomic.AtomicLong
/** Separate encrypted copy for deliberate tile reconnect; never used for automatic boot restore. */
object QuickSettingsProfiles {
    private const val STORE = "quick-settings-runtime"
    private val lock = Any()
    private val revision = AtomicLong()
    fun revision(): Long = revision.get()
    fun exists(context: Context): Boolean = context.getSystemService(UserManager::class.java).isUserUnlocked && RuntimeProfileStore(context, STORE).exists()
    fun load(context: Context): RuntimeProfileStore.Profile? = RuntimeProfileStore(context, STORE).load()
    fun remember(context: Context, request: VpnRuntime.Request): Boolean = synchronized(lock) {
        if (!request.rememberForTile || request.tileRevision != revision.get()) return@synchronized false
        val store = RuntimeProfileStore(context, STORE)
        try { store.save(RuntimeProfileStore.Profile(request.config, request.mode, request.packages)); true }
        catch (_: Exception) { runCatching { store.clear() }; false }
    }
    fun clear(context: Context) {
        revision.incrementAndGet()
        synchronized(lock) { RuntimeProfileStore(context, STORE).clear() }
        RaahVpnTileService.requestUpdate(context)
    }
}
