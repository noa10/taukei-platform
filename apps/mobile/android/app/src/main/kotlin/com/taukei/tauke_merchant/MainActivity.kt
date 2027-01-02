package com.taukei.tauke_merchant

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.RejectedExecutionException
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class MainActivity : FlutterActivity() {
    private val stationWorkers = stationExecutor()

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        MethodChannel(engine.dartExecutor.binaryMessenger, "taukei/setup").setMethodCallHandler { call, result ->
            try {
                stationWorkers.execute {
                    try {
                        val site = call.argument<String>("site")!!
                        val value = when (call.method) {
                            "ready" -> File(noBackupFilesDir, "station-${site}/host").isFile
                            "key" -> StationIdentity.publicKey(noBackupFilesDir, site)
                            "install" -> StationIdentity.install(noBackupFilesDir, site,
                                call.argument<String>("host")!!, call.argument<ByteArray>("ca")!!,
                                call.argument<ByteArray>("leaf")!!)
                            else -> error("Unknown setup operation")
                        }
                        runOnUiThread { result.success(value) }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("LOCKED", "Setup unavailable", null) }
                    }
                }
            } catch (_: RejectedExecutionException) {
                result.error("BUSY", "Setup busy", null)
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "taukei/station").setMethodCallHandler { call, result ->
            if (call.method != "post") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val args = call.arguments as? Map<*, *>
            val site = args?.get("site") as? String
            val host = args?.get("host") as? String
            val op = args?.get("op") as? String
            val bearer = args?.get("bearer") as? String
            val body = args?.get("body") as? ByteArray
            val expectedFingerprint = args?.get("expectedFingerprint") as? String
            if (site == null || host == null || op == null || bearer == null || body == null) {
                result.error("INVALID","Malformed station request",null)
                return@setMethodCallHandler
            }
            val started = System.nanoTime()
            try {
                stationWorkers.execute {
                    try {
                        val response = StationTransport.post(noBackupFilesDir, site, host, op, bearer, body, started, expectedFingerprint)
                        runOnUiThread { result.success(response) }
                    } catch (failure: StationRefused) {
                        runOnUiThread { result.error("REFUSED", "Station refused opening", mapOf("status" to failure.status, "code" to failure.code)) }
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
