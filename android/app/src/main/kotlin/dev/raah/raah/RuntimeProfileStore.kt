package dev.raah.raah

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Credentials stay in credential-protected, non-backed-up storage and authenticated ciphertext. */
class RuntimeProfileStore(private val context: Context, private val storeName: String = "active-runtime") {
    companion object {
        private val lock = Any()
        // Bump when existing compiled configurations need to be rebuilt with new routing policy.
        private const val COMPILED_PROFILE_REVISION = 2
        private const val REVISION_KEY = "compiled_profile_revision"
    }
    class Profile(val config: String, val mode: String, val packages: List<String>)

    private val file get() = File(context.noBackupFilesDir, "$storeName.enc")
    private val alias get() = "dev.raah.vpn.$storeName.v1"
    private val aad get() = "${context.packageName}:$storeName:v1".toByteArray(Charsets.UTF_8)
    private val control get() = context.getSharedPreferences("$storeName.control", Context.MODE_PRIVATE)

    fun exists(): Boolean = synchronized(lock) {
        val marker = control
        marker.getBoolean("restore_allowed", false) &&
            marker.getInt(REVISION_KEY, 0) == COMPILED_PROFILE_REVISION && file.isFile
    }

    fun save(profile: Profile) { synchronized(lock) {
        require(profile.config.isNotBlank() && profile.config.length <= 2 * 1024 * 1024)
        require(profile.mode in setOf("all", "include", "exclude"))
        require(profile.mode != "include" || profile.packages.isNotEmpty())
        val json = JSONObject().put("version", COMPILED_PROFILE_REVISION).put("config", profile.config)
            .put("mode", profile.mode).put("packages", JSONArray(profile.packages)).toString().toByteArray(Charsets.UTF_8)
        require(json.size <= 3 * 1024 * 1024 - 64)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        cipher.updateAAD(aad)
        val encrypted = cipher.doFinal(json)
        json.fill(0)
        val payload = ByteBuffer.allocate(5 + cipher.iv.size + encrypted.size)
            .put(byteArrayOf(0x52, 0x56, 0x50, 0x31)).put(cipher.iv.size.toByte()).put(cipher.iv).put(encrypted).array()
        val atomic = AtomicFile(file)
        val stream = atomic.startWrite()
        try {
            stream.write(payload)
            atomic.finishWrite(stream)
            file.setReadable(false, false)
            file.setReadable(true, true)
            file.setWritable(false, false)
            file.setWritable(true, true)
            check(control.edit().putBoolean("restore_allowed", true)
                .putInt(REVISION_KEY, COMPILED_PROFILE_REVISION).commit())
        } catch (error: Exception) {
            atomic.failWrite(stream)
            throw error
        } finally { payload.fill(0); encrypted.fill(0) }
    } }

    fun load(): Profile? { synchronized(lock) {
        if (!exists()) return null
        val payload = AtomicFile(file).readFully()
        require(payload.size in 34..(3 * 1024 * 1024))
        val buffer = ByteBuffer.wrap(payload)
        val magic = ByteArray(4).also { buffer.get(it) }
        require(magic.contentEquals(byteArrayOf(0x52, 0x56, 0x50, 0x31)))
        val ivLength = buffer.get().toInt() and 0xff
        require(ivLength == 12 && buffer.remaining() > ivLength + 16)
        val iv = ByteArray(ivLength).also { buffer.get(it) }
        val encrypted = ByteArray(buffer.remaining()).also { buffer.get(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(create = false), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad)
        val plaintext = cipher.doFinal(encrypted)
        try {
            val json = JSONObject(plaintext.toString(Charsets.UTF_8))
            require(json.getInt("version") == COMPILED_PROFILE_REVISION)
            val config = json.getString("config")
            val mode = json.getString("mode")
            val apps = json.getJSONArray("packages")
            require(config.isNotBlank() && config.length <= 2 * 1024 * 1024 && apps.length() <= 2048)
            require(mode in setOf("all", "include", "exclude"))
            val packages = (0 until apps.length()).map { apps.getString(it) }.distinct()
            require(mode != "include" || packages.isNotEmpty())
            return Profile(config, mode, packages)
        } finally { plaintext.fill(0); payload.fill(0); encrypted.fill(0) }
    } }

    fun clear() { synchronized(lock) {
        // Attempt every independent protection even when one storage service fails.
        val failures = mutableListOf<Exception>()
        fun attempt(action: () -> Unit) { try { action() } catch (error: Exception) { failures.add(error) } }
        attempt { check(control.edit().putBoolean("restore_allowed", false).remove(REVISION_KEY).commit()) }
        attempt {
            AtomicFile(file).delete()
            check(!file.exists() && !File(file.path + ".bak").exists() && !File(file.path + ".new").exists())
        }
        attempt {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (store.containsAlias(alias)) store.deleteEntry(alias)
            check(!store.containsAlias(alias))
        }
        failures.firstOrNull()?.let { throw IllegalStateException("Encrypted restart cleanup failed", it) }
    } }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create) { "Restart encryption key is unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).setRandomizedEncryptionRequired(true).build())
        }.generateKey()
    }
}
