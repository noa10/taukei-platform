package com.taukei.tauke_merchant

import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.*

internal class StationRefused(val status: Int, val code: String? = null) : Exception()

/** Explicit method/path mapping. The operation name is not a URL. */
internal data class StationRoute(val method: String, val path: String) {
    val requestLine get() = "$method $path"
    fun payload(body: ByteArray) = if (method == "GET") byteArrayOf() else body

    companion object {
        private val boundOpeningOps = setOf("opening", "opening-lookup", "opening-reconcile")
        private val canonicalPin = Regex("[0-9A-F]{2}(:[0-9A-F]{2}){31}")

        /** Verify the JSON precondition and transport pin agree before any key/network I/O. */
        fun checkOpeningPayloadFingerprint(op: String, expected: String?, readPayloadPin: () -> String?) {
            if (op !in boundOpeningOps) return
            require(expected != null && expected.matches(canonicalPin))
            check(readPayloadPin() == expected)
        }

        /** Fail closed if the installed certificate changed after scope was read. */
        fun checkOpeningFingerprint(op: String, expected: String?, der: ByteArray) {
            if (op !in boundOpeningOps) return
            require(expected != null && expected.matches(canonicalPin))
            val actual = MessageDigest.getInstance("SHA-256").digest(der).joinToString(":") {
                "%02X".format(it.toInt() and 0xff)
            }
            check(actual == expected)
        }

        /** Verify the peer-selected local certificate, not just the disk copy. */
        fun checkNegotiatedCertificate(configured: ByteArray, negotiated: ByteArray?) {
            check(negotiated != null && configured.contentEquals(negotiated))
        }

        fun resolve(op: String): StationRoute = when (op) {
            "catalog" -> StationRoute("GET", "/api/v1/catalog")
            "opening-scope" -> StationRoute("GET", "/api/v1/catalog/opening/scope")
            "opening" -> StationRoute("POST", "/api/v1/catalog/opening")
            "opening-lookup" -> StationRoute("POST", "/api/v1/catalog/opening/lookup")
            "opening-reconcile" -> StationRoute("POST", "/api/v1/catalog/opening/reconcile")
            "enroll", "quote", "open", "practice", "receipt", "reconcile", "dispatch" ->
                StationRoute("POST", "/api/v1/catalog/$op")
            else -> error("Unknown station operation")
        }
    }
}

/** Only an already provisioned key may authorize catalog operations. */
internal object StationTransport {
    // Serialize only KeyStore access for one site. Network calls and other
    // stations may proceed independently.
    private val chainLocks = ConcurrentHashMap<String, Any>()

    fun post(root: File, site: String, host: String, op: String, bearer: String, body: ByteArray, started: Long, expectedFingerprint: String?): String {
        val route = StationRoute.resolve(op)
        val requestLine = route.requestLine
        val payload = route.payload(body)
        require(bearer.matches(Regex("[A-Za-z0-9._-]{1,8192}")) && body.size <= 65536)
        StationRoute.checkOpeningPayloadFingerprint(op, expectedFingerprint) {
            val request = org.json.JSONObject(payload.decodeToString(throwOnInvalidSequence = true))
            check(request.keys().asSequence().toSet() == setOf("intentId", "shiftId", "openingSen", "expectedScope"))
            val expectedScope = request.getJSONObject("expectedScope")
            check(expectedScope.keys().asSequence().toSet() == setOf("installationId", "outletId", "staffId", "sessionVersion", "deviceFingerprint"))
            expectedScope.opt("deviceFingerprint") as? String
        }
        val entry = StationIdentity.open(site)
        val dir = File(root, "station-$site")
        require(host.matches(Regex("([a-z0-9-]+[.])+[a-z]{2,63}")) && File(dir,"host").readText() == host)
        fun cert(name: String) = File(dir,name).inputStream().use {
            CertificateFactory.getInstance("X.509").generateCertificate(it) as X509Certificate
        }
        val ca = cert("ca.crt")
        val leaf = cert("till.crt")
        ca.checkValidity()
        leaf.checkValidity()
        leaf.verify(ca.publicKey)
        check(leaf.publicKey.encoded.contentEquals(entry.certificate.publicKey.encoded))
        StationRoute.checkOpeningFingerprint(op, expectedFingerprint, leaf.encoded)
        val trust = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null)
            setCertificateEntry("ca",ca)
        }
        val tm = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(trust) }
        val keys = synchronized(chainLocks.computeIfAbsent(site) { Any() }) {
            KeyStore.getInstance("AndroidKeyStore").apply {
                load(null)
                setKeyEntry(StationIdentity.alias(site), entry.privateKey, null, arrayOf(leaf,ca))
            }
        }
        val km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys,null) }
        val ctx = SSLContext.getInstance("TLS").apply { init(km.keyManagers,tm.trustManagers,null) }
        fun requireFresh() {
            check(!Thread.currentThread().isInterrupted && System.nanoTime() - started < 15_000_000_000L)
        }
        requireFresh()
        return Socket().use { raw ->
            val destination = BuildConfig.TAILNET_IPV4.ifEmpty { host }
            raw.connect(InetSocketAddress(destination, 443), 5000)
            (ctx.socketFactory.createSocket(raw,host,443,true) as SSLSocket).use { socket ->
                val deadline = System.nanoTime() + 8_000_000_000L
                socket.soTimeout = 8000
                check("TLSv1.3" in socket.supportedProtocols)
                socket.enabledProtocols = arrayOf("TLSv1.3")
                socket.sslParameters = socket.sslParameters.apply { endpointIdentificationAlgorithm="HTTPS" }
                socket.startHandshake()
                // The provider may see other aliases in AndroidKeyStore.
                // Never send bearer or request bytes unless this handshake
                // actually presented this station's configured leaf.
                val negotiated = socket.session.localCertificates?.firstOrNull() as? X509Certificate
                StationRoute.checkNegotiatedCertificate(leaf.encoded, negotiated?.encoded)
                StationRoute.checkOpeningFingerprint(op, expectedFingerprint, negotiated!!.encoded)
                val headers = "$requestLine HTTP/1.1\r\nHost: $host\r\nAuthorization: Bearer $bearer\r\n" +
                    "Content-Type: application/json\r\nContent-Length: ${payload.size}\r\nConnection: close\r\n\r\n"
                // DNS and TLS can outlast the Flutter request. Check again
                // immediately before sending the non-retriable operation.
                requireFresh()
                socket.outputStream.apply { write(headers.toByteArray()); write(payload); flush() }
                // Direct station API only. Reject redirects, chunking and incomplete replies.
                val bytes = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                while (true) {
                    val remaining = (deadline - System.nanoTime()) / 1_000_000L
                    check(remaining > 0)
                    socket.soTimeout = remaining.toInt()
                    val n = socket.inputStream.read(buffer)
                    if (n < 0) break
                    check(bytes.size()+n <= 262144)
                    bytes.write(buffer,0,n)
                }
                val text = bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
                val head = text.substringBefore("\r\n\r\n").split("\r\n")
                val status = Regex("^HTTP/1\\.1 ([0-9]{3}) .*$").matchEntire(head.first())?.groupValues?.get(1)?.toInt()
                    ?: error("Invalid HTTP status")
                check(head.none { it.startsWith("Transfer-Encoding:",true) })
                val length = head.single { it.startsWith("Content-Length:",true) }.substringAfter(':').trim().toInt()
                val response = text.substringAfter("\r\n\r\n","")
                check(response.toByteArray().size == length)
                if (status != 200 && (op in setOf("opening-scope", "opening", "opening-lookup", "opening-reconcile") ||
                    (op == "open" && status in setOf(403, 409)))) {
                    val code = try {
                        val value = org.json.JSONObject(response).opt("code")
                        (value as? String)?.takeIf { it.matches(Regex("[A-Z0-9_]{1,100}")) }
                    } catch (_: org.json.JSONException) {
                        null
                    }
                    throw StationRefused(status, code)
                }
                check(status == 200)
                response
            }
        }
    }
}
