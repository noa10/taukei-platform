package com.taukei.tauke_merchant

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class MainActivity : FlutterActivity() {
    private val stationWorkers = ThreadPoolExecutor(
        4, 4, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(16)
    )

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "taukei/station").setMethodCallHandler { call, result ->
            if (call.method != "post") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val site = call.argument<String>("site")
            val host = call.argument<String>("host")
            val op = call.argument<String>("op")
            val bearer = call.argument<String>("bearer")
            val body = call.argument<ByteArray>("body")
            if (site == null || host == null || op == null || bearer == null || body == null) {
                result.error("INVALID","Malformed station request",null)
                return@setMethodCallHandler
            }
            try {
                stationWorkers.execute {
                    try {
                        val response = StationTransport.post(noBackupFilesDir, site, host, op, bearer, body)
                        runOnUiThread { result.success(response) }
                    } catch (failure: Exception) {
                        // Record only the exception type. Never log bearers or request bodies.
                        Log.w("TaukeiStation", "Station request failed: ${failure.javaClass.simpleName}")
                        runOnUiThread { result.error("LOCKED","Station unavailable",null) }
                    }
                }
            } catch (_: RejectedExecutionException) {
                result.error("BUSY","Station unavailable",null)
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

    override fun onDestroy() {
        stationWorkers.shutdownNow()
        super.onDestroy()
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
