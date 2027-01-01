package com.taukei.tauke_merchant

import org.junit.Test

class StationRouteTest {
    @Test fun openingOperationsUseFixedMethodPathAndPayload() {
        val expected = mapOf(
            "opening-scope" to "GET /api/v1/catalog/opening/scope",
            "opening" to "POST /api/v1/catalog/opening",
            "opening-lookup" to "POST /api/v1/catalog/opening/lookup",
            "opening-reconcile" to "POST /api/v1/catalog/opening/reconcile",
            "catalog" to "GET /api/v1/catalog",
            "receipt" to "POST /api/v1/catalog/receipt"
        )
        val body = byteArrayOf(1, 2, 3)
        for ((op, line) in expected) {
            val route = StationRoute.resolve(op)
            check(route.requestLine == line)
            check(route.payload(body).contentEquals(if (line.startsWith("GET ")) byteArrayOf() else body))
        }
        for (invalid in listOf("opening/lookup", "opening/scope", "opening-reconcile/extra", "unknown")) {
            try {
                StationRoute.resolve(invalid)
                error("Unknown operation was accepted")
            } catch (failure: IllegalStateException) {
                check(failure.message == "Unknown station operation")
            }
        }
    }
    @Test fun openingTransportRequiresUnchangedCertificateBinding() {
        // SHA-256 of ASCII "abc". No certificate or credential fixture.
        val der = "abc".toByteArray()
        val pin = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"
        for (op in listOf("opening", "opening-lookup", "opening-reconcile")) {
            StationRoute.checkOpeningFingerprint(op, pin, der)
            for (wrong in listOf(null, "bad", pin.lowercase(), pin.replaceFirst("BA", "AA"))) {
                var refused = false
                try {
                    StationRoute.checkOpeningFingerprint(op, wrong, der)
                } catch (_: IllegalArgumentException) {
                    refused = true
                } catch (_: IllegalStateException) {
                    refused = true
                }
                check(refused)
            }
        }
        StationRoute.checkOpeningFingerprint("opening-scope", null, der)
    }
    @Test fun openingPayloadFingerprintMustEqualCanonicalTransportFingerprint() {
        val pin = List(32) { "AA" }.joinToString(":")
        for (op in listOf("opening", "opening-lookup", "opening-reconcile")) {
            StationRoute.checkOpeningPayloadFingerprint(op, pin) { pin }
            for ((bridge, payload) in listOf(
                pin to null,
                pin to pin.lowercase(),
                pin to List(32) { "BB" }.joinToString(":"),
                null to pin,
                pin.lowercase() to pin.lowercase()
            )) {
                var refused = false
                try {
                    StationRoute.checkOpeningPayloadFingerprint(op, bridge) { payload }
                } catch (_: IllegalArgumentException) {
                    refused = true
                } catch (_: IllegalStateException) {
                    refused = true
                }
                check(refused)
            }
        }
        // Existing read-only and legacy routes do not carry this precondition.
        StationRoute.checkOpeningPayloadFingerprint("opening-scope", null) { error("Unexpected payload read") }
        StationRoute.checkOpeningPayloadFingerprint("open", null) { error("Unexpected payload read") }
    }

    @Test fun negotiatedLeafMustMatchConfiguredCertificate() {
        val configured = byteArrayOf(1, 2, 3)
        StationRoute.checkNegotiatedCertificate(configured, configured.copyOf())
        for (other in listOf(null, byteArrayOf(1, 2), byteArrayOf(1, 2, 4))) {
            var refused = false
            try {
                StationRoute.checkNegotiatedCertificate(configured, other)
            } catch (_: IllegalStateException) {
                refused = true
            }
            check(refused)
        }
    }
}
