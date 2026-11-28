package dev.raah.raah

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Fixed messages only. Exceptions and HTTP bodies can contain profile credentials. */
internal class ProbeFailure(val code: String, val safeMessage: String) : Exception(safeMessage)
internal enum class ProbeStage { PREPARE, ENGINE_SETUP, NETWORK, ENGINE_START, PROTECT, CONTROL_CONNECT, HTTPS, RESPONSE }
internal object ProbeErrors {
    fun failure(stage: ProbeStage, error: Exception): ProbeFailure {
        if (error is ProbeFailure) return error
        val timedOut = error is java.net.SocketTimeoutException
        val detail = when (stage) {
            ProbeStage.PREPARE -> "The profile could not be prepared for Real Delay."
            ProbeStage.ENGINE_SETUP -> "The VPN engine could not be initialized for Real Delay."
            ProbeStage.NETWORK -> "A physical network could not be selected for Real Delay."
            ProbeStage.ENGINE_START -> "The isolated VPN engine could not start for Real Delay."
            ProbeStage.PROTECT -> "Android could not protect the Real Delay control socket."
            ProbeStage.CONTROL_CONNECT -> "The local VPN engine control connection failed."
            ProbeStage.HTTPS -> if (timedOut) "The HTTPS test did not finish before its deadline." else "The local VPN engine connection ended during the HTTPS test."
            ProbeStage.RESPONSE -> "The local VPN engine returned an invalid Real Delay response."
        }
        // A local API timeout does not tell us whether outbound dial or target HTTPS stalled.
        val code = if (stage == ProbeStage.HTTPS && timedOut) "RD-TEST-TIMEOUT"
            else "RD-" + stage.name.replace('_', '-') + if (timedOut) "-TIMEOUT" else ""
        return ProbeFailure(code, "$detail ($code)")
    }

    fun coreCode(code: String?): ProbeFailure? {
        if (code == "RD-DELAY-ZERO") return ProbeFailure(code, "The HTTPS response completed too quickly to measure. Retry the test. ($code)")
        val parts = code?.split('-') ?: return null
        if (parts.size != 3 || parts[0] != "RD" || parts[1] !in setOf("REQUEST", "OUTBOUND", "HTTPS", "TEST")) return null
        val scope = if (parts[1] == "OUTBOUND") "The VPN server connection" else "The HTTPS test"
        val detail = when (parts[2]) {
            "DNS" -> "$scope could not resolve a hostname."
            "CERTIFICATE" -> "$scope failed certificate verification."
            "PIN" -> "The VPN server certificate does not match the subscription pin. Refresh the subscription and retry."
            "HEADER" -> "The VPN server TCP header exchange did not complete."
            "REFUSED" -> "$scope was refused."
            "NETWORK" -> "$scope could not reach the network."
            "RESET" -> "$scope was reset by the peer."
            "PERMISSION" -> "$scope was blocked by system permissions."
            "TIMEOUT" -> "$scope timed out."
            "CLOSED" -> "$scope closed before completion."
            "REALITY" -> "$scope failed REALITY authentication."
            "TLS" -> "$scope failed its TLS handshake."
            "ERROR" -> "$scope failed."
            else -> return null
        }
        return ProbeFailure(code, "$detail ($code)")
    }

    fun httpStatus(status: Int): ProbeFailure {
        val detail = when (status) {
            401, 403 -> "The local VPN engine rejected Real Delay authorization. Reconnect and retry."
            404 -> "The selected outbound is unavailable in the local VPN engine. Reconnect and retry."
            503 -> "HTTPS through the selected VPN outbound failed. The engine did not report the underlying cause."
            504 -> "HTTPS through the selected VPN outbound timed out."
            else -> "The local VPN engine rejected the Real Delay request."
        }
        val code = "RD-HTTP-$status"
        return ProbeFailure(code, "$detail ($code)")
    }
}

internal object ProbeSockets {
    fun protectControlSocket(socket: Socket, protector: (Socket) -> Boolean) {
        // Android Socket() does not create its FileDescriptor until bind/connect.
        // VpnService.protect(Socket) needs that descriptor before connect, so bind
        // only to loopback first. No control listener is exposed to the network.
        socket.bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0))
        check(protector(socket))
    }
}

internal fun interface ProbeAttempt {
    @Throws(Exception::class) fun run(url: String): Int
}
internal object ProbeTargets {
    const val PRIMARY = "https://www.gstatic.com/generate_204"
    const val ALTERNATE = "https://www.cloudflare.com/cdn-cgi/trace"
    fun measure(attempt: ProbeAttempt): Int {
        try {
            return attempt.run(PRIMARY)
        } catch (failure: ProbeFailure) {
            // A fresh connection can recover an interrupted TCP header exchange.
            val retry = failure.code == "RD-OUTBOUND-HEADER" || failure.code == "RD-TEST-TIMEOUT" ||
                failure.code == "RD-OUTBOUND-RESET" || failure.code == "RD-OUTBOUND-CLOSED" ||
                (failure.code.startsWith("RD-HTTPS-") && failure.code != "RD-HTTPS-CERTIFICATE")
            if (!retry) throw failure
            return attempt.run(ALTERNATE)
        }
    }
}

/** Both list Real Delay and tunnel health perform HTTPS through the selected core outbound. */
object LatencyProbe {
    private val workers = java.util.concurrent.ThreadPoolExecutor(0, 3, 30L, TimeUnit.SECONDS, java.util.concurrent.SynchronousQueue())
    private val deadlines = Executors.newSingleThreadScheduledExecutor()
    private val main = Handler(Looper.getMainLooper())

    private class ProbeUnavailable(val safeMessage: String) : Exception()

    class Session(val generation: Long, val port: Int, val secret: String, val target: String)

    fun unavailable(kind: String, message: String) = mapOf<String, Any>(
        "kind" to kind, "state" to "unavailable", "message" to message,
    )

    /** Never persist this modified configuration or expose the random controller secret to Dart. */
    fun prepare(config: String, generation: Long): Pair<String, Session> {
        val root = JSONObject(config)
        val target = root.getJSONObject("route").getString("final")
        validateTarget(root, target)
        val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        val secret = ByteArray(32).also { SecureRandom().nextBytes(it) }
            .joinToString("") { "%02x".format(it.toInt() and 255) }
        val experimental = root.optJSONObject("experimental") ?: JSONObject()
        experimental.put("clash_api", JSONObject().put("external_controller", "127.0.0.1:$port").put("secret", secret))
        root.put("experimental", experimental)
        return root.toString() to Session(generation, port, secret, target)
    }

    /** Every selectable member must use a proxy, including members not selected yet. */
    internal fun validateTarget(root: JSONObject, target: String) {
        val nodes = mutableMapOf<String, JSONObject>()
        for (key in listOf("outbounds", "endpoints")) {
            val entries = root.optJSONArray(key) ?: continue
            for (index in 0 until entries.length()) {
                val node = entries.getJSONObject(index)
                val tag = node.optString("tag")
                require(tag.isNotBlank() && nodes.put(tag, node) == null)
            }
        }
        fun checkNode(tag: String, visiting: Set<String>) {
            require(tag !in visiting)
            val node = requireNotNull(nodes[tag])
            val type = node.optString("type")
            require(type.isNotBlank() && type !in setOf("direct", "block", "dns"))
            if (type in setOf("selector", "urltest")) {
                val members = node.getJSONArray("outbounds")
                require(members.length() > 0)
                for (index in 0 until members.length()) checkNode(members.getString(index), visiting + tag)
            }
        }
        try {
            checkNode(target, emptySet())
        } catch (_: Exception) {
            throw ProbeUnavailable("Real Delay requires a proxy outbound without a direct fallback.")
        }
    }

    /** No inbounds, persistent cache, services or external control socket are inherited. */
    fun isolatedConfig(config: String): String {
        val root = JSONObject(CoreSetup.withProtectedSockets(config))
        if ((root.optJSONArray("endpoints")?.length() ?: 0) != 0) {
            throw ProbeUnavailable("Real delay for this protocol requires an active connection.")
        }
        root.remove("inbounds")
        root.remove("services")
        root.remove("experimental")
        root.put("log", JSONObject().put("disabled", true))
        val route = root.getJSONObject("route")
        route.remove("rules")
        route.remove("rule_set")
        root.optJSONObject("dns")?.remove("rules")
        return root.toString()
    }

    fun probe(
        context: Context, connected: Boolean, config: String?, locate: Boolean = false,
        quick: Boolean = false, callback: (Map<String, Any>) -> Unit
    ) {
        val kind = if (locate) "location" else "https"
        if (locate && !connected) {
            callback(unavailable(kind, "Connect the VPN before checking its country.")); return
        }
        val service = RaahVpnService.instance
        val session = if (connected) service?.latencySession else null
        if (connected && (session == null || !VpnRuntime.isGeneration(session.generation) || VpnRuntime.status()["state"] != "connected")) {
            val message = if (VpnRuntime.status()["state"] == "connected")
                "Real Delay is unavailable for this active configuration."
            else "Connect the VPN before testing tunnel HTTPS."
            callback(unavailable(kind, message)); return
        }
        if (!connected && (config.isNullOrBlank() || config.length > 2 * 1024 * 1024)) {
            callback(unavailable(kind, "A valid server configuration is required for Real Delay.")); return
        }
        val completed = AtomicBoolean(false)
        val controlSocket = java.util.concurrent.atomic.AtomicReference<Socket?>()
        val isolated = java.util.concurrent.atomic.AtomicReference<io.nekohasekai.libbox.CommandServer?>()
        fun finish(value: Map<String, Any>) {
            if (!completed.compareAndSet(false, true)) return
            runCatching { controlSocket.getAndSet(null)?.close() }
            main.post {
                if (connected && (service?.latencySession !== session || !VpnRuntime.isGeneration(session!!.generation))) {
                    callback(unavailable(kind, "The VPN connection changed. Test again."))
                } else callback(value)
            }
        }
        val stage = java.util.concurrent.atomic.AtomicReference(ProbeStage.PREPARE)
        fun failed(error: Exception): Map<String, Any> {
            val diagnostic = ProbeErrors.failure(stage.get(), error)
            return mapOf("kind" to kind, "state" to "failed", "code" to diagnostic.code, "message" to diagnostic.safeMessage)
        }
        val timeoutMillis = when {
            !connected -> 22000L
            quick && !locate -> 4000L
            else -> 12500L
        }
        val timeout = deadlines.schedule({
            finish(failed(java.net.SocketTimeoutException()))
            // Interrupt startup without blocking the deadline scheduler or live VPN queue.
            isolated.get()?.let { core -> Thread({ runCatching { core.closeService() } }, "raah-probe-cancel").start() }
        }, timeoutMillis, TimeUnit.MILLISECONDS)
        try { workers.execute {
            try {
                val probeSession = if (connected) session!! else {
                    val (probeConfig, newSession) = prepare(isolatedConfig(config!!), -1)
                    stage.set(ProbeStage.ENGINE_SETUP)
                    CoreSetup.ensure(context)
                    check(!completed.get())
                    stage.set(ProbeStage.NETWORK)
                    val platform = ProbePlatform(context)
                    stage.set(ProbeStage.ENGINE_START)
                    val core = io.nekohasekai.libbox.Libbox.newCommandServer(platform, platform)
                    isolated.set(core)
                    check(!completed.get())
                    // Do NOT call core.start(): it owns the live VPN's command.sock.
                    core.startOrReloadService(probeConfig, io.nekohasekai.libbox.OverrideOptions().apply { autoRedirect = false })
                    check(!completed.get())
                    newSession
                }
                if (locate) {
                    check(!completed.get())
                    Socket().use { socket ->
                        controlSocket.set(socket)
                        try {
                            check(!completed.get() && service?.latencySession === session && VpnRuntime.isGeneration(probeSession.generation))
                            stage.set(ProbeStage.PROTECT)
                            ProbeSockets.protectControlSocket(socket) { service!!.protect(it) }
                            val location = exitLocation(socket, probeSession) { stage.set(it) }
                            finish(mapOf("kind" to kind, "state" to "ok") + location)
                        } finally {
                            controlSocket.compareAndSet(socket, null)
                        }
                    }
                } else {
                    val delay = ProbeTargets.measure { url ->
                        check(!completed.get())
                        Socket().use { socket ->
                            controlSocket.set(socket)
                            try {
                                check(!completed.get())
                                stage.set(ProbeStage.PROTECT)
                                RaahVpnService.instance?.let { vpn -> ProbeSockets.protectControlSocket(socket) { vpn.protect(it) } }
                                try {
                                    httpsDelay(socket, probeSession, url) { stage.set(it) }
                                } catch (error: Exception) {
                                    throw ProbeErrors.failure(stage.get(), error)
                                }
                            } finally {
                                controlSocket.compareAndSet(socket, null)
                            }
                        }
                    }
                    finish(mapOf("kind" to kind, "state" to "ok", "milliseconds" to delay))
                }
            } catch (error: ProbeUnavailable) {
                finish(unavailable(kind, error.safeMessage))
            } catch (error: Exception) {
                finish(failed(error))
            } catch (_: LinkageError) {
                finish(unavailable(kind, "The VPN engine is unavailable or incompatible."))
            } finally {
                timeout.cancel(false)
                isolated.getAndSet(null)?.let { core ->
                    runCatching { core.closeService() }
                    runCatching { core.close() }
                }
            }
        } } catch (_: java.util.concurrent.RejectedExecutionException) {
            timeout.cancel(false)
            finish(unavailable(kind, "Other Real Delay tests are still running. Try again shortly."))
        }
    }

    internal fun httpsDelay(socket: Socket, session: Session, testUrl: String = ProbeTargets.PRIMARY, onStage: (ProbeStage) -> Unit = {}): Int {
        val url = URLEncoder.encode(testUrl, "UTF-8")
        val body = controlResponse(socket, session, "delay?url=$url&timeout=5000", onStage)
        val delay = body.get("delay")
        check(delay is Number && delay.toDouble().isFinite())
        val milliseconds = delay.toDouble()
        check(milliseconds in 0.0..5000.0 && milliseconds == kotlin.math.floor(milliseconds))
        return milliseconds.toInt()
    }

    private fun exitLocation(socket: Socket, session: Session, onStage: (ProbeStage) -> Unit): Map<String, String> {
        val body = controlResponse(socket, session, "raah-location", onStage)
        val value = body.get("countryCode")
        check(value is String && Regex("[A-Z]{2}").matches(value))
        check(value in java.util.Locale.getISOCountries())
        val ip = body.opt("ipAddress") as? String
        return buildMap {
            put("countryCode", value)
            if (ip != null && Regex("[0-9a-fA-F:.]{2,45}").matches(ip)) {
                put("ipAddress", ip)
            }
        }
    }

    private fun controlResponse(socket: Socket, session: Session, endpoint: String, onStage: (ProbeStage) -> Unit): JSONObject {
        onStage(ProbeStage.CONTROL_CONNECT)
        socket.soTimeout = 6000
        socket.connect(InetSocketAddress("127.0.0.1", session.port), 500)
        val target = URLEncoder.encode(session.target, "UTF-8").replace("+", "%20")
        // HTTP/1.0 with connection close avoids chunked framing. Only this authenticated
        // loopback control request is plaintext; the core's actual test is HTTPS.
        val request = "GET /proxies/$target/$endpoint HTTP/1.0\r\n" +
            "Host: 127.0.0.1:${session.port}\r\nAuthorization: Bearer ${session.secret}\r\nConnection: close\r\n\r\n"
        onStage(ProbeStage.HTTPS)
        socket.getOutputStream().write(request.toByteArray(Charsets.US_ASCII))
        val bytes = socket.getInputStream().readBytesBounded(16 * 1024)
        onStage(ProbeStage.RESPONSE)
        val response = bytes.toString(Charsets.UTF_8)
        val status = response.lineSequence().first().split(' ').getOrNull(1)?.toIntOrNull()
        check(status != null && status in 100..599)
        val body = response.substringAfter("\r\n\r\n", "")
        if (status != 200) {
            val code = if (status == 503 || status == 504)
                runCatching { JSONObject(body).optString("code") }.getOrNull() else null
            throw ProbeErrors.coreCode(code) ?: ProbeErrors.httpStatus(status)
        }
        return JSONObject(body)
    }

    private fun java.io.InputStream.readBytesBounded(limit: Int): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(1024)
        while (true) {
            val count = read(buffer)
            if (count < 0) break
            check(output.size() + count <= limit)
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }
}
