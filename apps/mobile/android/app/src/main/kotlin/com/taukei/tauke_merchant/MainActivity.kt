package com.taukei.tauke_merchant

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "taukei/device").setMethodCallHandler { call, result ->
            val site = call.arguments as? String
            if (call.method != "open" || (site != "a" && site != "b")) {
                result.notImplemented()
            } else {
                try {
                    result.success(openKey("device-$site"))
                } catch (_: Exception) {
                    result.error("LOCKED", "Enrollment unavailable", null)
                }
            }
        }
    }

    // Import a disposable enrollment once. Never regenerate a missing key
    // for existing ciphertext, or fall back to plaintext on an integrity failure.
    @Synchronized
    private fun openKey(alias: String): ByteArray {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val sealedFile = File(noBackupFilesDir, "$alias.bin")
        val source = getDatabasePath(alias).resolve("till.key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val existing = store.getKey(alias, null) as? SecretKey
        if (!sealedFile.exists()) {
            check(existing == null && source.length() in 1L..16384L)
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            generator.init(KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            cipher.init(Cipher.ENCRYPT_MODE, generator.generateKey())
            check(cipher.iv.size == 12)
            val temp = File(noBackupFilesDir, "$alias.tmp")
            val bytes = source.readBytes()
            try {
                temp.outputStream().use {
                    it.write(cipher.iv)
                    it.write(cipher.doFinal(bytes))
                    it.fd.sync()
                }
            } finally { bytes.fill(0) }
            check(temp.renameTo(sealedFile))
            check(source.delete())
        }
        check(!source.exists() && sealedFile.length() in 29L..16412L)
        val blob = sealedFile.readBytes()
        cipher.init(Cipher.DECRYPT_MODE, store.getKey(alias, null), GCMParameterSpec(128, blob, 0, 12))
        return cipher.doFinal(blob, 12, blob.size - 12)
    }
}
