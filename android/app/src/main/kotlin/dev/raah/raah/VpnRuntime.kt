package dev.raah.raah

import android.os.Handler
import android.os.Looper
import android.content.Context
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.atomic.AtomicLong

/** In-process state only. Configuration credentials are never put in an Intent. */
object VpnRuntime {
    class Request(val generation: Long, val config: String, val mode: String, val packages: List<String>,
        val externalStart: Boolean = false, val rememberForTile: Boolean = true,
        val tileRevision: Long = QuickSettingsProfiles.revision())

    private val main = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArraySet<(Map<String, Any>) -> Unit>()
    private val generation = AtomicLong(0)
    @Volatile private var current: Map<String, Any> = mapOf("state" to "disconnected")
    @Volatile var pending: Request? = null
    @Volatile private var appContext: Context? = null
    fun initialize(context: Context) { appContext = context.applicationContext }

    fun status(): Map<String, Any> = current

    @Synchronized fun begin(config: String, mode: String, packages: List<String>): Request {
        return Request(generation.incrementAndGet(), config, mode, packages).also {
            pending = it
            publish("connecting", "Starting VPN tunnel…")
        }
    }

    @Synchronized fun beginReplacement(active: Request, config: String, mode: String, packages: List<String>): Request? {
        if (!isCurrent(active) || current["state"] != "connected") return null
        return Request(generation.incrementAndGet(), config, mode, packages).also {
            pending = null
            publish("connecting", "Switching VPN profile…")
        }
    }

    fun isCurrent(request: Request): Boolean = generation.get() == request.generation
    fun isGeneration(token: Long): Boolean = generation.get() == token

    @Synchronized fun beginRestoration(externalStart: Boolean = false): Long {
        val token = generation.incrementAndGet()
        pending = null
        publish("connecting", "Restoring VPN tunnel…", externalStart = externalStart, externalStartId = token)
        return token
    }

    @Synchronized fun finishRestoration(token: Long, profile: RuntimeProfileStore.Profile, externalStart: Boolean = false): Request? {
        if (generation.get() != token) return null
        return Request(token, profile.config, profile.mode, profile.packages, externalStart, rememberForTile = false)
    }

    @Synchronized fun storeIfCurrent(context: Context, request: Request): Boolean {
        if (!isCurrent(request)) return false
        RuntimeProfileStore(context).save(RuntimeProfileStore.Profile(request.config, request.mode, request.packages))
        return true
    }

    @Synchronized fun cancel(): Long {
        val token = generation.incrementAndGet()
        pending = null
        return token
    }
    @Synchronized fun cancelIfGeneration(token: Long): Long? = if (isGeneration(token)) cancel() else null
    @Synchronized fun cancelStartupIfConnecting(token: Long): Long? =
        if (isGeneration(token) && current["state"] == "connecting") cancel() else null
    @Synchronized fun publishIfGeneration(token: Long, state: String, message: String? = null): Boolean {
        if (!isGeneration(token)) return false
        publish(state, message)
        return true
    }

    @Synchronized fun publishIfCurrent(request: Request, state: String, message: String? = null, startedAt: Long? = null): Boolean {
        if (!isCurrent(request)) return false
        publish(state, message, startedAt, request.externalStart, request.generation)
        return true
    }

    @Synchronized fun publishReplacementRejection(request: Request, previous: Map<String, Any>, message: String): Boolean {
        if (!isCurrent(request)) return false
        publishSnapshot(previous + ("replacementError" to message))
        return true
    }

    @Synchronized fun publishStartupFailure(token: Long, message: String, trafficBlocked: Boolean): Boolean {
        if (!isGeneration(token)) return false
        val status = mutableMapOf<String, Any>("state" to "error", "message" to message)
        if (trafficBlocked) status["trafficBlocked"] = true
        publishSnapshot(status)
        return true
    }

    @Synchronized fun publish(state: String, message: String? = null, startedAt: Long? = null,
        externalStart: Boolean = false, externalStartId: Long = 0) {
        val next = mutableMapOf<String, Any>("state" to state)
        message?.let { next["message"] = it }
        startedAt?.let { next["startedAt"] = it }
        if (externalStart) { next["externalStart"] = true; next["externalStartId"] = externalStartId }
        publishSnapshot(next)
    }

    private fun publishSnapshot(next: Map<String, Any>) {
        val snapshot = next.toMap()
        current = snapshot
        main.post {
            // A queued UI callback must not resurrect a cancelled connection.
            if (current === snapshot) {
                listeners.forEach { it(snapshot) }
                appContext?.let { RaahVpnTileService.requestUpdate(it) }
            }
        }
    }

    fun addListener(listener: (Map<String, Any>) -> Unit) { listeners.add(listener) }
    fun removeListener(listener: (Map<String, Any>) -> Unit) { listeners.remove(listener) }
}
