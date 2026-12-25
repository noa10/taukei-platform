package com.taukei.tauke_merchant

import java.io.File
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@Synchronized
internal fun reconcileEnrollment(
    source: File, envelope: File, existing: SecretKey?, generate: () -> SecretKey
): ByteArray {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    val committed = File(envelope.parentFile, envelope.nameWithoutExtension + ".committed")
    var key = existing
    if (!envelope.exists()) {
        check(!committed.exists())
        check(source.isFile && source.length() in 1L..16384L)
        // A previous process may have committed the alias but not the file.
        key = key ?: generate()
        cipher.init(Cipher.ENCRYPT_MODE, key)
        check(cipher.iv.size == 12)
        val temp = File(envelope.parentFile, envelope.nameWithoutExtension + ".tmp")
        val bytes = source.readBytes()
        try {
            temp.outputStream().use {
                it.write(cipher.iv)
                it.write(cipher.doFinal(bytes))
                it.fd.sync()
            }
        } finally { bytes.fill(0) }
        check(temp.renameTo(envelope))
    }
    check(key != null && envelope.isFile && envelope.length() in 29L..16412L)
    val blob = envelope.readBytes()
    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob, 0, 12))
    val clear = cipher.doFinal(blob, 12, blob.size - 12)
    try {
        if (source.exists()) {
            check(source.isFile && source.length() == clear.size.toLong())
            val pending = source.readBytes()
            try { check(clear.contentEquals(pending)) } finally { pending.fill(0) }
            check(source.delete())
        }
        if (!committed.exists()) {
            committed.outputStream().use { it.write(1); it.fd.sync() }
        }
        return clear
    } catch (e: Exception) {
        clear.fill(0)
        throw e
    }
}
