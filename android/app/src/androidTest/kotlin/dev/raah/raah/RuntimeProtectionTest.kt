package dev.raah.raah

import android.app.Activity
import android.app.Instrumentation
import android.content.Context
import android.os.Bundle
import io.nekohasekai.libbox.Libbox
import java.io.File
import java.security.KeyStore
import java.util.UUID

/** Run on a guest/device; these tests never create a VPN or change system routes. */
class RuntimeProtectionTest(private val context: Context) {

    fun encryptedRestartProfileRoundTripsAndRejectsTampering() {
        val name = "instrumentation-${UUID.randomUUID()}"
        val store = RuntimeProfileStore(context, name)
        val marker = "private-secret-${UUID.randomUUID()}"
        val profile = RuntimeProfileStore.Profile("{\"password\":\"$marker\"}", "include", listOf("example.browser"))
        try {
            store.save(profile)
            val file = File(context.noBackupFilesDir, "$name.enc")
            val ciphertext = file.readBytes()
            check(!ciphertext.toString(Charsets.ISO_8859_1).contains(marker))
            val loaded = requireNotNull(store.load())
            check(profile.config == loaded.config && profile.mode == loaded.mode && profile.packages == loaded.packages)
            ciphertext[ciphertext.lastIndex] = (ciphertext.last().toInt() xor 1).toByte()
            file.writeBytes(ciphertext)
            check(runCatching { store.load() }.isFailure) { "Modified ciphertext must not produce a profile" }
        } finally { store.clear() }
    }

    fun explicitClearDeletesCiphertextAndKeystoreKey() {
        val name = "instrumentation-${UUID.randomUUID()}"
        val store = RuntimeProfileStore(context, name)
        try {
            store.save(RuntimeProfileStore.Profile("{\"server\":\"example.invalid\"}", "all", emptyList()))
            check(store.exists())
            store.clear()
            check(!store.exists() && store.load() == null)
            val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            check(!keys.containsAlias("dev.raah.vpn.$name.v1"))
        } finally { store.clear() }
    }

    fun legacyCompiledRuntimeAndTileProfilesCannotBeRestored() {
        for (kind in listOf("active", "tile")) {
            val name = "instrumentation-$kind-legacy-${UUID.randomUUID()}"
            val file = File(context.noBackupFilesDir, "$name.enc")
            val control = context.getSharedPreferences("$name.control", Context.MODE_PRIVATE)
            try {
                file.writeBytes(byteArrayOf(0x52, 0x56, 0x50, 0x31))
                check(control.edit().putBoolean("restore_allowed", true).commit())
                val store = RuntimeProfileStore(context, name)
                check(!store.exists()) { "A legacy restore marker must not authorize a compiled profile" }
                check(store.load() == null && file.isFile)
            } finally {
                file.delete()
                control.edit().clear().commit()
            }
        }
    }

    fun plaintextConfigurationAndCrashSnapshotsCannotBeWritten() {
        val base = File(context.cacheDir, "privacy-${UUID.randomUUID()}")
        try {
            val legacy = File(base, "oom_reports/old/configuration.json")
            legacy.parentFile!!.mkdirs()
            legacy.writeText("private-runtime-password")
            CorePrivacy.prepare(base)
            check(!legacy.exists())
            val snapshot = File(base, "configuration.json")
            check(snapshot.isDirectory)
            check(runCatching { snapshot.writeText("private-runtime-password") }.isFailure)
            val crashOutput = File(base, "CrashReport-raah.log")
            check(crashOutput.canonicalPath == "/dev/null")
            crashOutput.writeText("private-runtime-password")
            check(crashOutput.readText().isEmpty())
        } finally { base.deleteRecursively() }
    }

    fun nativeStartupRepairsLegacySocketProtectionIdempotently() {
        for (route in listOf("", """, "route":{"final":"proxy","auto_detect_interface":false}""")) {
            val original = """{"outbounds":[{"type":"socks","tag":"proxy","server":"192.0.2.1","server_port":443}]$route}"""
            val repaired = CoreSetup.withProtectedSockets(original)
            val json = org.json.JSONObject(repaired)
            check(json.getJSONObject("route").getBoolean("auto_detect_interface"))
            check(json.getJSONArray("outbounds").toString() == org.json.JSONObject(original).getJSONArray("outbounds").toString())
            check(CoreSetup.withProtectedSockets(repaired) == repaired)
            check(!original.contains("\"auto_detect_interface\":true"))
            if (route.isNotEmpty()) check(json.getJSONObject("route").getString("final") == "proxy")
        }
    }

    fun realDelayConfigurationCannotCreateTunOrPersistControllerCredentials() {
        val original = """{"inbounds":[{"type":"tun"}],"services":[{}],"experimental":{"cache_file":{"enabled":true}},"route":{"final":"proxy / one","rules":[{}],"rule_set":[{}]},"dns":{"rules":[{}]},"outbounds":[{"type":"socks","tag":"proxy / one"}]}"""
        val sanitized = LatencyProbe.isolatedConfig(original)
        val (config, session) = LatencyProbe.prepare(sanitized, 73)
        val json = org.json.JSONObject(config)
        check(!json.has("inbounds") && !json.has("services"))
        check(json.getJSONObject("route").getBoolean("auto_detect_interface"))
        check(!json.getJSONObject("route").has("rule_set"))
        check(!json.getJSONObject("experimental").has("cache_file"))
        check(session.target == "proxy / one" && session.generation == 73L)
        check(session.secret.length == 64 && !original.contains(session.secret))
        check(json.getJSONObject("experimental").getJSONObject("clash_api")
            .getString("external_controller") == "127.0.0.1:${session.port}")
        check(LatencyProbe.prepare(sanitized, 74).second.secret != session.secret)
        check(runCatching { LatencyProbe.isolatedConfig("""{"endpoints":[{}]}""") }.isFailure)
    }

    fun realDelayRejectsDirectFallbackAndAcceptsActiveEndpoints() {
        val direct = org.json.JSONObject("""{"outbounds":[{"type":"direct","tag":"direct"},{"type":"selector","tag":"choice","outbounds":["direct"]}]}""")
        check(runCatching { LatencyProbe.validateTarget(direct, "direct") }.isFailure)
        check(runCatching { LatencyProbe.validateTarget(direct, "choice") }.isFailure)
        val endpoint = org.json.JSONObject("""{"endpoints":[{"type":"wireguard","tag":"wg"}]}""")
        LatencyProbe.validateTarget(endpoint, "wg")
        val cycle = org.json.JSONObject("""{"outbounds":[{"type":"selector","tag":"a","outbounds":["a"]}]}""")
        check(runCatching { LatencyProbe.validateTarget(cycle, "a") }.isFailure)
    }

    fun realDelayControlRequestAuthenticatesAndRejectsFailure() {
        for ((status, body, expected) in listOf(
            Triple(200, """{"delay":42}""", 42),
            Triple(200, """{"delay":0}""", 0),
            Triple(200, """{"delay":"42"}""", null),
            Triple(200, """{"delay":5001}""", null),
            Triple(200, """{"delay":-1}""", null),
            Triple(200, """{"delay":1.5}""", null),
            Triple(503, """{"delay":42,"message":"private-secret"}""", null),
            Triple(503, """{"code":"RD-OUTBOUND-REFUSED","message":"private-secret"}""", null),
            Triple(503, """{"code":"RD-HTTPS-CERTIFICATE","message":"private-secret"}""", null),
            Triple(503, """{"code":"RD-HTTPS-private-secret","message":"private-secret"}""", null),
            Triple(401, """{"message":"private-secret"}""", null),
            Triple(404, "{}", null),
            Triple(504, "{}", null),
        )) {
            java.net.ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1")).use { listener ->
                val received = java.util.concurrent.atomic.AtomicReference<String>()
                val server = Thread {
                    listener.accept().use { socket ->
                        socket.soTimeout = 3000
                        val reader = socket.getInputStream().bufferedReader()
                        val lines = mutableListOf<String>()
                        while (true) { val line = reader.readLine() ?: break; if (line.isEmpty()) break; lines.add(line) }
                        received.set(lines.joinToString("\n"))
                        socket.getOutputStream().write("HTTP/1.0 $status Test\r\nContent-Length: ${body.length}\r\n\r\n$body".toByteArray())
                    }
                }.apply { start() }
                val result = java.net.Socket().use { socket ->
                    var protected = false
                    ProbeSockets.protectControlSocket(socket) { bound ->
                        check(bound.isBound && bound.localAddress.isLoopbackAddress && !bound.isConnected)
                        protected = true
                        true
                    }
                    check(protected)
                    runCatching { LatencyProbe.httpsDelay(socket, LatencyProbe.Session(0, listener.localPort, "test-secret", "proxy / one")) }
                }
                server.join(3500)
                check(!server.isAlive)
                check(received.get().contains("Authorization: Bearer test-secret"))
                check(received.get().contains("/proxies/proxy%20%2F%20one/delay?"))
                check(received.get().contains("https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204"))
                if (expected != null) check(result.getOrThrow() == expected) else {
                    val error = requireNotNull(result.exceptionOrNull())
                    if (status != 200) {
                        check(error is ProbeFailure)
                        val expectedCode = if (status == 503 || status == 504)
                            ProbeErrors.coreCode(org.json.JSONObject(body).optString("code"))?.code else null
                        check(error.code == (expectedCode ?: "RD-HTTP-$status"))
                        check(!error.safeMessage.contains("private-secret"))
                    }
                }
            }
        }
    }

    fun realDelayStageFailuresDoNotExposeRawErrors() {
        for (stage in ProbeStage.entries) {
            val result = ProbeErrors.failure(stage, IllegalStateException("secret-password at private.example"))
            check(!result.safeMessage.contains("secret-password"))
            check(!result.safeMessage.contains("private.example"))
            check(result.code.startsWith("RD-"))
        }
        val timeout = ProbeErrors.failure(ProbeStage.HTTPS, java.net.SocketTimeoutException("secret"))
        check(timeout.code == "RD-TEST-TIMEOUT")
        val local = ProbeErrors.failure(ProbeStage.CONTROL_CONNECT, java.net.ConnectException("secret"))
        check(local.code == "RD-CONTROL-CONNECT")
        val native = ProbeFailure("RD-HTTP-503", "Safe outbound failure (RD-HTTP-503).")
        check(ProbeErrors.failure(ProbeStage.RESPONSE, native) === native)
    }

    fun packagedNativeCoreIsThePinnedCompatibleVersion() {
        check(Libbox.version().removePrefix("v") == "1.14.4")
    }

    fun quickSettingsServiceIntentNeverCarriesCredentials() {
        val service = QuickSettingsActions.serviceIntent(context, 913L)
        check(service.extras!!.keySet() == setOf(RaahVpnService.EXTRA_TILE_GENERATION))
        check(service.getLongExtra(RaahVpnService.EXTRA_TILE_GENERATION, -1L) == 913L)
    }

    fun quickSettingsStateUsesLiveRuntimeRatherThanSavedCredentials() {
        check(QuickSettingsTileState.fromRuntime("disconnected", false, true).mode == QuickSettingsMode.INACTIVE)
        check(QuickSettingsTileState.fromRuntime("disconnected", true, true).mode == QuickSettingsMode.UNAVAILABLE)
        check(QuickSettingsTileState.fromRuntime("connecting", false, false).mode == QuickSettingsMode.ACTIVE)
        check(QuickSettingsTileState.fromRuntime("connected", true, true).mode == QuickSettingsMode.ACTIVE)
        check(QuickSettingsTileState.fromRuntime("disconnecting", true, true).mode == QuickSettingsMode.UNAVAILABLE)
        check(QuickSettingsTileState.fromRuntime("error", false, false).subtitle == "Set up in Raah")
        check(QuickSettingsTileState.fromRuntime("disconnected", false, true, hasPermission = false).subtitle == "Set up in Raah")
        check(QuickSettingsTileState.fromRuntime("disconnected", false, true).subtitle == "Tap to connect")
    }

    fun oldServiceGenerationCannotCancelOrOverwriteNewTileStart() {
        val old = VpnRuntime.beginRestoration()
        val external = VpnRuntime.beginRestoration(externalStart = true)
        check(VpnRuntime.status()["externalStart"] == true && VpnRuntime.status()["externalStartId"] == external)
        check(VpnRuntime.cancelIfGeneration(old) == null)
        check(!VpnRuntime.publishIfGeneration(old, "disconnected"))
        check(VpnRuntime.isGeneration(external) && VpnRuntime.status()["state"] == "connecting")
        val stopped = requireNotNull(VpnRuntime.cancelIfGeneration(external))
        check(!VpnRuntime.publishIfGeneration(external, "connected"))
        check(VpnRuntime.publishIfGeneration(stopped, "disconnected"))
    }

    fun activeReplacementRequiresTheCurrentConnectedGeneration() {
        val active = VpnRuntime.begin("original", "all", emptyList())
        try {
            check(VpnRuntime.beginReplacement(active, "replacement", "all", emptyList()) == null)
            check(VpnRuntime.publishIfCurrent(active, "connected"))
            val next = requireNotNull(VpnRuntime.beginReplacement(active, "replacement", "include", listOf("example.browser")))
            check(VpnRuntime.pending == null && VpnRuntime.isCurrent(next))
            check(next.rememberForTile && next.mode == "include" && next.packages == listOf("example.browser"))
            check(!VpnRuntime.publishIfCurrent(active, "connected"))
            check(VpnRuntime.beginReplacement(next, "later", "all", emptyList()) == null)
            VpnRuntime.cancel()
            check(!VpnRuntime.publishIfCurrent(next, "connected"))
        } finally {
            VpnRuntime.publishIfGeneration(VpnRuntime.cancel(), "disconnected")
        }
    }

    fun rejectedReplacementPreservesTheLiveConnection() {
        val active = VpnRuntime.begin("original", "all", emptyList())
        try {
            check(VpnRuntime.publishIfCurrent(active, "connected", "VPN tunnel active", 42L))
            val previous = VpnRuntime.status()
            val next = requireNotNull(VpnRuntime.beginReplacement(active, "invalid", "all", emptyList()))
            check(VpnRuntime.publishReplacementRejection(next, previous, "Invalid configuration"))
            check(VpnRuntime.status()["state"] == "connected")
            check(VpnRuntime.status()["startedAt"] == 42L)
            check(VpnRuntime.status()["replacementError"] == "Invalid configuration")
            check(VpnRuntime.cancelStartupIfConnecting(next.generation) == null)
            VpnRuntime.cancel()
            check(!VpnRuntime.publishReplacementRejection(next, previous, "Stale failure"))
        } finally {
            VpnRuntime.publishIfGeneration(VpnRuntime.cancel(), "disconnected")
        }
    }

    fun retainedTunnelErrorBelongsToTheCurrentGeneration() {
        val failed = VpnRuntime.begin("startup", "all", emptyList())
        try {
            check(VpnRuntime.publishStartupFailure(failed.generation, "Startup failed", trafficBlocked = true))
            check(VpnRuntime.status()["state"] == "error" && VpnRuntime.status()["trafficBlocked"] == true)
            check(QuickSettingsTileState.fromRuntime("error", true, false, trafficBlocked = true).mode == QuickSettingsMode.ACTIVE)
            val retry = VpnRuntime.begin("retry", "all", emptyList())
            check(!VpnRuntime.publishStartupFailure(failed.generation, "Stale failure", trafficBlocked = true))
            check(VpnRuntime.status()["state"] == "connecting")
            val timeout = requireNotNull(VpnRuntime.cancelStartupIfConnecting(retry.generation))
            check(VpnRuntime.publishStartupFailure(timeout, "Startup timed out", trafficBlocked = false))
            check(VpnRuntime.status()["trafficBlocked"] != true)
        } finally {
            VpnRuntime.publishIfGeneration(VpnRuntime.cancel(), "disconnected")
        }
    }

    fun tileStyleSelectionRemainsEncryptedAfterActiveRestartIsCleared() {
        val unique = UUID.randomUUID().toString()
        val active = RuntimeProfileStore(context, "instrumentation-active-$unique")
        val tileName = "instrumentation-tile-$unique"
        val tile = RuntimeProfileStore(context, tileName)
        val profile = RuntimeProfileStore.Profile("{\"password\":\"private-tile-secret-$unique\"}", "exclude", listOf("example.browser"))
        try {
            active.save(profile)
            tile.save(profile)
            active.clear()
            check(!active.exists())
            val reloaded = requireNotNull(tile.load())
            check(reloaded.config == profile.config && reloaded.mode == profile.mode && reloaded.packages == profile.packages)
            check(!File(context.noBackupFilesDir, "$tileName.enc").readBytes().toString(Charsets.ISO_8859_1).contains("private-tile-secret"))
            tile.clear()
            check(!tile.exists())
        } finally { active.clear(); tile.clear() }
    }
}

/** Standard Android instrumentation result protocol, with no additional network-fetched runner. */
class RuntimeProtectionInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments); start() }
    override fun onStart() {
        val suite = RuntimeProtectionTest(targetContext)
        val tests = linkedMapOf<String, () -> Unit>(
            "encryptedRestartProfileRoundTripsAndRejectsTampering" to suite::encryptedRestartProfileRoundTripsAndRejectsTampering,
            "explicitClearDeletesCiphertextAndKeystoreKey" to suite::explicitClearDeletesCiphertextAndKeystoreKey,
            "legacyCompiledRuntimeAndTileProfilesCannotBeRestored" to suite::legacyCompiledRuntimeAndTileProfilesCannotBeRestored,
            "plaintextConfigurationAndCrashSnapshotsCannotBeWritten" to suite::plaintextConfigurationAndCrashSnapshotsCannotBeWritten,
            "nativeStartupRepairsLegacySocketProtectionIdempotently" to suite::nativeStartupRepairsLegacySocketProtectionIdempotently,
            "realDelayConfigurationCannotCreateTunOrPersistControllerCredentials" to suite::realDelayConfigurationCannotCreateTunOrPersistControllerCredentials,
            "realDelayStageFailuresDoNotExposeRawErrors" to suite::realDelayStageFailuresDoNotExposeRawErrors,
            "realDelayRejectsDirectFallbackAndAcceptsActiveEndpoints" to suite::realDelayRejectsDirectFallbackAndAcceptsActiveEndpoints,
            "realDelayControlRequestAuthenticatesAndRejectsFailure" to suite::realDelayControlRequestAuthenticatesAndRejectsFailure,
            "packagedNativeCoreIsThePinnedCompatibleVersion" to suite::packagedNativeCoreIsThePinnedCompatibleVersion,
            "quickSettingsServiceIntentNeverCarriesCredentials" to suite::quickSettingsServiceIntentNeverCarriesCredentials,
            "quickSettingsStateUsesLiveRuntimeRatherThanSavedCredentials" to suite::quickSettingsStateUsesLiveRuntimeRatherThanSavedCredentials,
            "oldServiceGenerationCannotCancelOrOverwriteNewTileStart" to suite::oldServiceGenerationCannotCancelOrOverwriteNewTileStart,
            "activeReplacementRequiresTheCurrentConnectedGeneration" to suite::activeReplacementRequiresTheCurrentConnectedGeneration,
            "rejectedReplacementPreservesTheLiveConnection" to suite::rejectedReplacementPreservesTheLiveConnection,
            "retainedTunnelErrorBelongsToTheCurrentGeneration" to suite::retainedTunnelErrorBelongsToTheCurrentGeneration,
            "tileStyleSelectionRemainsEncryptedAfterActiveRestartIsCleared" to suite::tileStyleSelectionRemainsEncryptedAfterActiveRestartIsCleared,
        )
        var failures = 0
        tests.entries.forEachIndexed { index, (name, test) ->
            val status = Bundle().apply {
                putString("id", "RaahNativeProtection")
                putString("class", RuntimeProtectionTest::class.java.name)
                putString("test", name)
                putInt("numtests", tests.size)
                putInt("current", index + 1)
            }
            sendStatus(1, status)
            try { test(); sendStatus(0, status) }
            catch (error: Throwable) {
                failures++
                status.putString("stack", error.javaClass.name + "\n" + error.stackTrace.take(8).joinToString("\n"))
                sendStatus(-2, status)
            }
        }
        finish(if (failures == 0) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle().apply {
            putInt("tests", tests.size); putInt("passed", tests.size - failures); putInt("failed", failures)
            putString("stream", "Raah native protection: ${tests.size - failures}/${tests.size} passed\n")
        })
    }
}
