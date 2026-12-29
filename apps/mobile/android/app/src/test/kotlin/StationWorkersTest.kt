package com.taukei.tauke_merchant

import java.util.concurrent.CountDownLatch
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Test

class StationWorkersTest {
    @Test fun saturatedStationNeverDispatchesALateClaim() {
        val executor = stationExecutor()
        val started = CountDownLatch(4)
        val release = CountDownLatch(1)
        val dispatched = AtomicBoolean()
        try {
            repeat(4) {
                executor.execute {
                    started.countDown()
                    release.await()
                }
            }
            check(started.await(5, TimeUnit.SECONDS))
            try {
                executor.execute { dispatched.set(true) }
                error("Claim should be rejected immediately")
            } catch (_: RejectedExecutionException) {
                check(executor.queue.isEmpty())
            }
        } finally {
            release.countDown()
            executor.shutdown()
            check(executor.awaitTermination(5, TimeUnit.SECONDS))
        }
        check(!dispatched.get())
    }
}
