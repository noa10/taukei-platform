package com.taukei.tauke_merchant

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.spec.ECGenParameterSpec

/** Call provision only during explicit enrollment. Opening never replaces a lost key. */
internal object StationIdentity {
    private const val provider = "AndroidKeyStore"
    private val sitePattern = Regex("[a-z][a-z0-9-]{2,31}")
    fun alias(site: String): String {
        require(site.matches(sitePattern) && !site.contains("synthetic"))
        return "station-v1-$site"
    }

    @Synchronized
    fun provision(site: String): ByteArray {
        val name = alias(site)
        val store = KeyStore.getInstance(provider).apply { load(null) }
        check(!store.containsAlias(name))
        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, provider)
        generator.initialize(KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            // Conscrypt supplies the precomputed TLS handshake digest to ECDSA.
            .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
            .build())
        generator.generateKeyPair()
        try {
            return open(site).certificate.publicKey.encoded
        } catch (failure: Exception) {
            // Only this call's new entry can be removed, never a pre-existing enrollment.
            try {
                store.deleteEntry(name)
            } catch (cleanup: Exception) {
                failure.addSuppressed(cleanup)
            }
            throw failure
        }
    }

    @Synchronized
    fun open(site: String): KeyStore.PrivateKeyEntry {
        val store = KeyStore.getInstance(provider).apply { load(null) }
        val entry = store.getEntry(alias(site), null) as? KeyStore.PrivateKeyEntry
            ?: error("Station not enrolled")
        check(entry.privateKey.encoded == null)
        check(hardware(entry.privateKey))
        return entry
    }

    @Suppress("DEPRECATION")
    private fun hardware(key: PrivateKey): Boolean {
        val info = KeyFactory.getInstance(key.algorithm, provider)
            .getKeySpec(key, KeyInfo::class.java)
        return if (Build.VERSION.SDK_INT >= 31)
            info.securityLevel == KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT ||
                info.securityLevel == KeyProperties.SECURITY_LEVEL_STRONGBOX
        else info.isInsideSecureHardware
    }
}
