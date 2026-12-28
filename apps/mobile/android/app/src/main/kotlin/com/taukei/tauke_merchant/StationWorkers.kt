package com.taukei.tauke_merchant

import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

// Never queue a destructive request behind a slow station operation.
// Saturation returns BUSY immediately to the Flutter caller.
internal fun stationExecutor() = ThreadPoolExecutor(
    4, 4, 0L, TimeUnit.MILLISECONDS, SynchronousQueue<Runnable>()
)
