package dev.raah.raah

import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.DragAndDropPermissions
import android.view.DragEvent
import com.google.zxing.DecodeHintType
import com.google.zxing.client.android.Intents
import com.journeyapps.barcodescanner.CaptureActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.libbox.Libbox
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val VPN_PERMISSION = 4107
        private const val NOTIFICATION_PERMISSION = 4108
        private const val QR_CAPTURE = 4109
        private const val MAX_DROPPED_FILES = 5000
        private const val PROFILE_FILE_CHANNEL = "dev.raah.vpn/profile_files"
        private const val PROFILE_DROP_CHANNEL = "dev.raah.vpn/profile_file_drop"
        private const val MAX_PROFILE_FILE_BYTES = 8 * 1024 * 1024 + 2048
        private const val QR_CHANNEL = "dev.raah.vpn/qr_import"
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val fileWorker = Executors.newSingleThreadExecutor()
    private data class DropBatch(val id: Int, val files: List<Uri>, val permission: DragAndDropPermissions?)
    private var dropBatch: DropBatch? = null
    private var nextDropId = 0
    private var profileDropSink: EventChannel.EventSink? = null
    private var eventSink: EventChannel.EventSink? = null
    private var connectResult: MethodChannel.Result? = null
    private var qrCaptureResult: MethodChannel.Result? = null
    private var permissionRequest: VpnRuntime.Request? = null
    private val protectionRequests = mutableSetOf<Int>()

    private val listener: (Map<String, Any>) -> Unit = { status ->
        eventSink?.success(status)
        if (status["state"] in setOf("connected", "error", "disconnected")) {
            val rejection = status["replacementError"] as? String
            completeConnection(if (rejection == null) status else mapOf("state" to "error", "message" to rejection))
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.decorView.setOnDragListener { _, event ->
            when (event.action) {
                DragEvent.ACTION_DRAG_STARTED -> profileDropSink != null
                DragEvent.ACTION_DROP -> receiveProfileDrop(event)
                else -> true
            }
        }
    }

    private fun receiveProfileDrop(event: DragEvent): Boolean {
        val sink = profileDropSink ?: return false
        val clip = event.clipData ?: return false
        if (dropBatch != null) return false
        if (clip.itemCount !in 1..MAX_DROPPED_FILES) {
            sink.success(mapOf("error" to "Drop up to $MAX_DROPPED_FILES files at a time."))
            return true
        }
        val files = (0 until clip.itemCount).mapNotNull { index ->
            clip.getItemAt(index).uri?.takeIf { it.scheme == "content" }
        }
        if (files.isEmpty()) return false
        val id = ++nextDropId
        dropBatch = DropBatch(id, files, requestDragAndDropPermissions(event))
        sink.success(mapOf("id" to id, "count" to files.size))
        return true
    }

    private fun releaseProfileDrop() {
        dropBatch?.permission?.release()
        dropBatch = null
    }

    private fun readDroppedFile(uri: Uri, result: MethodChannel.Result) {
        fileWorker.execute {
            val payload = runCatching {
                val name = runCatching {
                    contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                }.getOrNull() ?: "configuration"
                val bytes = contentResolver.openInputStream(uri)?.use { input ->
                    val data = ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        require(data.size() + count <= MAX_PROFILE_FILE_BYTES)
                        data.write(buffer, 0, count)
                    }
                    data.toByteArray()
                } ?: error("Missing file")
                mapOf("name" to name, "bytes" to bytes)
            }.getOrNull()
            main.post {
                if (payload != null) result.success(payload)
                else result.error("FILE_UNREADABLE", "The dropped file could not be read.", null)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, QR_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "scan") scanQrCode(result) else result.notImplemented()
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, PROFILE_DROP_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    profileDropSink = events
                }

                override fun onCancel(arguments: Any?) {
                    profileDropSink = null
                    releaseProfileDrop()
                }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PROFILE_FILE_CHANNEL)
            .setMethodCallHandler { call, result ->
                val id = call.argument<Int>("id")
                val batch = dropBatch?.takeIf { it.id == id }
                when (call.method) {
                    "read" -> {
                        val index = call.argument<Int>("index")
                        val uri = index?.let { batch?.files?.getOrNull(it) }
                        if (uri != null) readDroppedFile(uri, result)
                        else result.error("FILE_UNAVAILABLE", "The dropped file is unavailable.", null)
                    }
                    "release" -> {
                        if (batch != null) releaseProfileDrop()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        VpnRuntime.initialize(applicationContext)
        VpnRuntime.addListener(listener)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.raah.vpn/control")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "capabilities" -> result.success(capabilities())
                    "status" -> result.success(VpnRuntime.status())
                    "saveQuickSettingsProfile" -> {
                        val config = call.argument<String>("config")
                        val packages = call.argument<List<String>>("packages") ?: emptyList()
                        val mode = call.argument<String>("appsMode") ?: "all"
                        if (config.isNullOrBlank() || packages.size > 2048) {
                            result.error("INVALID_INPUT", "Provide a valid Quick Settings VPN profile.", null)
                        } else worker.execute {
                            val saved = runCatching {
                                if (VpnService.prepare(applicationContext) == null) {
                                    QuickSettingsProfiles.update(applicationContext, RuntimeProfileStore.Profile(config, mode, packages))
                                }
                            }.isSuccess
                            main.post {
                                if (saved) result.success(true)
                                else result.error("TILE_PROFILE_SAVE_FAILED", "Could not save the Quick Settings VPN profile.", null)
                            }
                        }
                    }
                    "clearQuickSettingsProfile" -> {
                        if (VpnRuntime.status()["externalStart"] == true && VpnRuntime.status()["state"] == "connecting")
                            QuickSettingsActions.stop(applicationContext)
                        worker.execute {
                            val cleared = runCatching { QuickSettingsProfiles.clear(applicationContext) }.isSuccess
                            main.post {
                                if (cleared) result.success(true)
                                else result.error("TILE_PROFILE_CLEAR_FAILED", "Could not remove the saved tile profile.", null)
                            }
                        }
                    }
                    "probeLatency" -> LatencyProbe.probe(applicationContext,
                        call.argument<Boolean>("connected") == true,
                        call.argument<String>("config"),
                        call.argument<Boolean>("locate") == true,
                        call.argument<Boolean>("quick") == true,
                    ) { value -> result.success(value) }
                    "protectionStatus", "getProtectionStatus" -> {
                        val id = ProtectionStatus.request(this) { status -> result.success(status) }
                        if (id >= 0) protectionRequests.add(id)
                    }
                    "openVpnSettings", "protectSettings", "openProtectionSettings", "setKillSwitch" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_VPN_SETTINGS))
                            result.success(ProtectionStatus.snapshot(this) + mapOf("settingsOpened" to true, "requiresUserAction" to true))
                        } catch (_: Exception) {
                            result.error("SETTINGS_UNAVAILABLE", "Android VPN settings are unavailable.", null)
                        }
                    }
                    "openIpMapAttribution" -> {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://db-ip.com/")))
                            result.success(null)
                        } catch (_: Exception) {
                            result.error("UNAVAILABLE", "Could not open the IP data provider website.", null)
                        }
                    }
                    "openTimeZoneSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_DATE_SETTINGS))
                            result.success(null)
                        } catch (_: Exception) {
                            result.error("SETTINGS_UNAVAILABLE", "Android date and time settings are unavailable.", null)
                        }
                    }
                    "connect", "replaceActive" -> {
                        val config = call.argument<String>("config")
                        val mode = call.argument<String>("appsMode") ?: "all"
                        val packages = call.argument<List<String>>("packages") ?: emptyList()
                        if (config.isNullOrBlank() || config.length > 2 * 1024 * 1024 ||
                            mode !in setOf("all", "include", "exclude") ||
                            (mode == "include" && packages.isEmpty()) || packages.size > 2048) {
                            result.error("INVALID_INPUT", "Provide a valid VPN configuration and app selection.", null)
                        } else if (call.method == "replaceActive") {
                            val service = RaahVpnService.instance
                            if (connectResult == null && service?.replaceActive(config, mode, packages.distinct()) == true) {
                                connectResult = result
                            } else {
                                result.error("REPLACEMENT_UNAVAILABLE", "The active VPN service cannot switch profiles.", null)
                            }
                        } else if (connectResult != null || VpnRuntime.status()["state"] in setOf("connecting", "connected", "disconnecting")) {
                            result.error("BUSY", "A VPN connection is already active or changing.", null)
                        } else if (capabilities()["available"] != true) {
                            result.error("CORE_UNAVAILABLE", "The VPN engine is unavailable.", null)
                        } else {
                            connectResult = result
                            val request = VpnRuntime.begin(config, mode, packages.distinct())
                            if (RaahVpnService.instance?.retryRetained(request) != true) {
                                permissionRequest = request
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                    checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                                    requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION)
                                } else prepareVpn(request)
                            }
                        }
                    }
                    "disconnect" -> {
                        permissionRequest = null
                        VpnRuntime.cancel()
                        completeConnection(mapOf("state" to "disconnected"))
                        val service = RaahVpnService.instance
                        if (service == null) {
                            if (runCatching { RuntimeProfileStore(this).clear() }.isSuccess) VpnRuntime.publish("disconnected")
                            else VpnRuntime.publish("error", "Could not remove the saved restart profile.")
                        } else {
                            service.disconnect()
                        }
                        result.success(VpnRuntime.status())
                    }
                    "listApps" -> worker.execute {
                        val apps = runCatching {
                            @Suppress("DEPRECATION")
                            packageManager.getInstalledApplications(0)
                                .filter { it.packageName != packageName }
                                .sortedBy { packageManager.getApplicationLabel(it).toString().lowercase() }
                                .map { app ->
                                    mapOf(
                                        "id" to app.packageName,
                                        "name" to packageManager.getApplicationLabel(app).toString(),
                                        "system" to (app.flags and ApplicationInfo.FLAG_SYSTEM != 0),
                                    )
                                }
                        }.getOrNull()
                        main.post {
                            if (apps == null) result.error("APPS_UNAVAILABLE", "Could not load the installed apps.", null)
                            else result.success(apps)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.raah.vpn/events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    eventSink = events
                    events.success(VpnRuntime.status())
                }
                override fun onCancel(arguments: Any?) { eventSink = null }
            })
    }

    private fun capabilities(): Map<String, Any?> = ProtectionStatus.snapshot(this) + try {
        val version = Libbox.version().removePrefix("v")
        if (version == "1.14.4") mapOf("available" to true, "version" to version)
        else mapOf("available" to false, "message" to "The VPN engine version is incompatible.")
    } catch (_: LinkageError) {
        mapOf("available" to false, "message" to "The VPN engine could not be loaded.")
    } catch (_: Exception) {
        mapOf("available" to false, "message" to "The VPN engine is unavailable.")
    }

    private fun prepareVpn(request: VpnRuntime.Request) {
        if (!VpnRuntime.isCurrent(request)) return
        try {
            val permission = VpnService.prepare(this)
            if (permission != null) {
                permissionRequest = request
                @Suppress("DEPRECATION")
                startActivityForResult(permission, VPN_PERMISSION)
            } else {
                permissionRequest = null
                startTunnel(request)
            }
        } catch (_: Exception) {
            permissionRequest = null
            VpnRuntime.cancel()
            VpnRuntime.publish("error", "Could not request Android VPN permission.")
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == NOTIFICATION_PERMISSION) permissionRequest?.let { prepareVpn(it) }
    }

    private fun startTunnel(request: VpnRuntime.Request) {
        if (!VpnRuntime.isCurrent(request)) return
        val intent = Intent(this, RaahVpnService::class.java).setAction(RaahVpnService.ACTION_CONNECT)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent)
            else startService(intent)
        } catch (_: Exception) {
            VpnRuntime.cancel()
            VpnRuntime.publish("error", "Could not start the Android VPN service.")
        }
    }

    @Suppress("DEPRECATION")
    private fun scanQrCode(result: MethodChannel.Result) {
        if (qrCaptureResult != null) {
            result.error("SCAN_BUSY", "A QR scan is already open.", null)
            return
        }
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            result.error("NO_CAMERA", "This device does not have a camera. Choose a QR image instead.", null)
            return
        }
        val scan = Intent(this, CaptureActivity::class.java)
            .setAction(Intents.Scan.ACTION)
            .putExtra(Intents.Scan.FORMATS, "QR_CODE")
            .putExtra(DecodeHintType.TRY_HARDER.name, true)
            .putExtra(Intents.Scan.PROMPT_MESSAGE, "Place the QR code inside the frame")
            .putExtra(Intents.Scan.BEEP_ENABLED, false)
            .putExtra(Intents.Scan.SCAN_TYPE, Intents.Scan.MIXED_SCAN)
            .putExtra(Intents.Scan.ORIENTATION_LOCKED, false)
            .putExtra(Intents.Scan.SHOW_MISSING_CAMERA_PERMISSION_DIALOG, false)
        qrCaptureResult = result
        try {
            startActivityForResult(scan, QR_CAPTURE)
        } catch (_: Exception) {
            qrCaptureResult = null
            result.error("SCAN_UNAVAILABLE", "Could not open the camera. Choose a QR image instead.", null)
        }
    }

    @Deprecated("Android activity result bridge for VPN consent and QR scanning")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == QR_CAPTURE) {
            val result = qrCaptureResult ?: return
            qrCaptureResult = null
            if (data?.getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false) == true) {
                result.error("CAMERA_DENIED", "Allow camera access in Android settings or choose a QR image.", null)
            } else {
                val text = if (resultCode == Activity.RESULT_OK) data?.getStringExtra(Intents.Scan.RESULT) else null
                result.success(text)
            }
            return
        }
        if (requestCode != VPN_PERMISSION) return
        val request = permissionRequest ?: return
        permissionRequest = null
        if (!VpnRuntime.isCurrent(request)) return
        if (resultCode == Activity.RESULT_OK) startTunnel(request)
        else {
            VpnRuntime.cancel()
            VpnRuntime.publish("error", "VPN permission was not granted.")
        }
    }

    private fun completeConnection(status: Map<String, Any>) {
        val result = connectResult
        connectResult = null
        result?.success(status)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        VpnRuntime.removeListener(listener)
        protectionRequests.forEach { ProtectionStatus.cancel(it) }
        protectionRequests.clear()
        if (permissionRequest != null) {
            permissionRequest = null
            VpnRuntime.cancel()
            VpnRuntime.publish("disconnected", "VPN connection cancelled.")
        }
        eventSink = null
        connectResult = null
        qrCaptureResult?.success(null)
        qrCaptureResult = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, QR_CHANNEL).setMethodCallHandler(null)
        profileDropSink = null
        releaseProfileDrop()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PROFILE_FILE_CHANNEL).setMethodCallHandler(null)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, PROFILE_DROP_CHANNEL).setStreamHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        worker.shutdown()
        fileWorker.shutdown()
        super.onDestroy()
    }
}
