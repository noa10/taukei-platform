package com.taukei.tauke_merchant

import android.os.Build
import java.io.File
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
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
    fun publicKey(root: File, site: String): ByteArray {
        val store = KeyStore.getInstance(provider).apply { load(null) }
        if (store.containsAlias(alias(site))) return open(site).certificate.publicKey.encoded
        check(!File(root, "station-$site").exists())
        return provision(site)
    }

    @Synchronized
    fun install(root: File, site: String, host: String, caBytes: ByteArray, leafBytes: ByteArray): Boolean {
        fun certificate(bytes: ByteArray): X509Certificate {
            require(bytes.size in 1..16384)
            val cert = CertificateFactory.getInstance("X.509")
                .generateCertificate(bytes.inputStream()) as X509Certificate
            check(cert.encoded.contentEquals(bytes))
            cert.checkValidity()
            return cert
        }
        val ca = certificate(caBytes)
        val leaf = certificate(leafBytes)
        check(ca.basicConstraints >= 0 && leaf.basicConstraints < 0)
        leaf.verify(ca.publicKey)
        check(leaf.publicKey.encoded.contentEquals(open(site).certificate.publicKey.encoded))
        val target = File(root, "station-$site")
        check(!target.exists())
        val staging = File(root, "setup-${java.util.UUID.randomUUID()}")
        check(staging.mkdir())
        try {
            File(staging, "ca.crt").writeBytes(caBytes)
            File(staging, "till.crt").writeBytes(leafBytes)
            File(staging, "host").writeText(host)
            check(staging.renameTo(target))
        } finally {
            staging.deleteRecursively()
        }
        return true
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
