package com.taukei.tauke_merchant

import java.io.File
import java.nio.file.Files
import javax.crypto.KeyGenerator
import org.junit.Test

class EnrollmentTest {
    @Test fun restartAtBothBoundaries() {
        val dir = Files.createTempDirectory("enrollment").toFile()
        try {
            val key = KeyGenerator.getInstance("AES").generateKey()
            val source = File(dir, "till.key")
            val sealed = File(dir, "device-a.bin")
            val bytes = "disposable".toByteArray()
            fun restart() = reconcileEnrollment(source, sealed, key) { error("alias replaced") }
            source.writeBytes(bytes)
            File(dir,"device-a.tmp").writeText("interrupted")
            check(restart().contentEquals(bytes) && !source.exists())
            val original = sealed.readBytes()
            source.writeBytes(bytes)
            check(restart().contentEquals(bytes) && !source.exists())
            check(original.contentEquals(sealed.readBytes()))
            source.writeText("unexpected")
            check(runCatching { restart() }.isFailure && source.exists())
            source.writeBytes(bytes)
            sealed.writeBytes(original.copyOf(19))
            check(runCatching { restart() }.isFailure && source.exists())
            check(sealed.delete())
            check(runCatching { restart() }.isFailure && source.exists())
            check(source.delete())
            check(runCatching { restart() }.isFailure)
        } finally { dir.deleteRecursively() }
    }
}
