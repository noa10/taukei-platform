package com.taukei.tauke_merchant

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "taukei/station").setMethodCallHandler { call, result ->
            if (call.method != "post") {
                result.notImplemented()
            } else {
                Thread {
                    try {
                        val response = StationTransport.post(noBackupFilesDir, call.argument<String>("site")!!,
                            call.argument<String>("host")!!, call.argument<String>("op")!!,
                            call.argument<String>("bearer")!!, call.argument<ByteArray>("body")!!)
                        runOnUiThread { result.success(response) }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("LOCKED","Station unavailable",null) }
                    }
                }.start()
            }
        }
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
        val existing = store.getKey(alias, null) as? SecretKey
        return reconcileEnrollment(source, sealedFile, existing) {
            check(!store.containsAlias(alias))
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            generator.init(KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            generator.generateKey()
        }
    }
}
