package snailjob

import std.fs.{Path, exists, rename}
import std.sync.{AtomicBool, AtomicInt64}

/** 验证暂停排空、重启补报、磁盘故障恢复及通信就绪状态。 */
func persistenceRuntimeChecks(): Unit {
    println("Checking persistentPauseDrainChecks")
    persistentPauseDrainChecks()
    println("Checking persistentResultRecoveryChecks")
    persistentResultRecoveryChecks()
    println("Checking persistentIoRecoveryChecks")
    persistentIoRecoveryChecks()
    println("Checking healthCommunicationChecks")
    healthCommunicationChecks()
}

/** 验证暂停不阻止已有队列推进，超时和并发恢复不会伪报排空。 */
func persistentPauseDrainChecks(): Unit {
    // server：真实 h2c 通信的本地模拟调度服务。
    let server = RuntimeTestServer()
    server.start()
    // directory：本用例独占的结果目录。
    let directory = resultTestDirectory()
    // config：只包含模拟身份的持久化配置。
    let config = runtimeConfig(server.port)
    config.resultStoreDirectory = directory.toString()
    config.maxConcurrentTasks = 1
    config.maxConcurrentPerJob = 1
    config.maxQueuedTasks = 2
    // gate：决定在途业务何时允许结束。
    let gate = AtomicBool(false)
    // calls：实际业务函数调用次数，用于检查暂停和恢复没有重放业务。
    let calls = AtomicInt64(0)
    // client：本次持久化和排空测试的客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            context =>
                calls.fetchAdd(1)
                while (!gate.load()) {
                    context.checkCancellation()
                    sleep(Duration.millisecond * 10)
                }
                ExecuteResult.success()
        }
    )
    // driver：向本客户端下发任务的独立 RPC 驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(client.health().isLive && client.health().isReady && client.health().resultStoreHealthy,
            "registered durable client is live and ready")
        check(driver.dispatch(1001, 1, 2001), "first durable task admitted")
        check(driver.dispatch(1002, 1, 2001), "second durable task queued")
        client.pause()
        client.pause()
        check(client.health().isPaused && client.health().isLive && !client.health().isReady,
            "manual pause removes readiness without changing liveness")
        check(!driver.dispatch(1003, 1, 2002), "pause rejects a new dispatch")
        check(driver.dispatch(1001, 1, 2001), "pause still acknowledges known duplicate identity")
        check(!client.drain(timeoutSeconds: 0), "zero-time drain does not claim running work is empty")
        // waiting：不持有生命周期锁的排空等待。
        let waiting = spawn {client.drain(timeoutSeconds: 5)}
        sleep(Duration.millisecond * 100)
        client.resume()
        check(!waiting.get(), "concurrent resume interrupts drain with false")
        client.pause()
        gate.store(true)
        check(client.drain(timeoutSeconds: 5), "pause drains previously queued work and reports")
        check(calls.load() == 2 && client.health().isDrained && !client.health().isReady,
            "drained client stays paused and queued business ran once")
        check(!client.health().toJsonString().contains(config.token), "health JSON excludes credentials")
        client.resume()
        check(driver.dispatch(1003, 1, 2002), "resume admits new business")
        awaitRuntime({=> server.result(1003) == 3}, "resumed task result confirmed")
    } finally {
        gate.store(true)
        client.close()
        server.stop()
    }
    try {
        server.start()
        // restored：沿用目录和回调地址的新客户端，业务回调仅用于新任务。
        let restored = SnailJobClient(config)
        restored.register(
            "work",
            {
                _ =>
                    calls.fetchAdd(1)
                    ExecuteResult.success()
            }
        )
        try {
            restored.start()
            // restoredDriver：新监听实例使用独立驱动，不透明重放旧连接上的失败请求。
            let restoredDriver = RuntimeDriver(config)
            check(restored.health().recoveredResults == 3 && restored.metrics().pendingResults == 0,
                "restart restores acknowledged terminal records for deduplication")
            check(restoredDriver.dispatch(1001, 1, 2001) && calls.load() == 3,
                "restored terminal identity never invokes business again")
        } finally {
            restored.close()
        }
    } finally {
        server.stop()
        removeResultTestDirectory(directory)
    }
    check(client.health().state == ClientState.Closed && !client.health().isReady,
        "normal close completes health lifecycle")
}

/** 验证已经完成但未确认的结果在重启后补报，业务不会再次执行。 */
func persistentResultRecoveryChecks(): Unit {
    // server：先拒绝结果确认，重启客户端后再允许确认。
    let server = RuntimeTestServer()
    server.rejectResults.store(true)
    server.start()
    // directory：两次客户端启动共用的独占结果目录。
    let directory = resultTestDirectory()
    // config：保留相同身份和回调端口以模拟生产实例重启。
    let config = runtimeConfig(server.port)
    config.resultStoreDirectory = directory.toString()
    config.shutdownGraceSeconds = 0
    // calls：跨两次客户端启动累计的业务调用次数。
    let calls = AtomicInt64(0)
    // first：产生待补报持久化结果的客户端。
    let first = SnailJobClient(config)
    first.register(
        "work",
        {
            _ =>
                calls.fetchAdd(1)
                ExecuteResult.success()
        }
    )
    // driver：保持目标回调地址不变的 RPC 驱动。
    let driver = RuntimeDriver(config)
    try {
        first.start()
        check(driver.dispatch(1101, 1, 2101), "task requiring restart recovery admitted")
        awaitRuntime({
            => first.metrics().pendingResults == 1 && first.health().pendingPersistence == 0 &&
                server.resultAttempts.load() > 0
        }, "completed result is durable before negative acknowledgement")
        first.close()
        server.rejectResults.store(false)
        // second：恢复结果但不执行旧业务的新客户端。
        let second = SnailJobClient(config)
        second.register(
            "work",
            {
                _ =>
                    calls.fetchAdd(1)
                    ExecuteResult.success()
            }
        )
        try {
            second.start()
            // restoredDriver：只向恢复后的新监听连接发送验证请求。
            let restoredDriver = RuntimeDriver(config)
            awaitRuntime({=> second.metrics().pendingResults == 0 && server.result(1101) == 3},
                "restart reports unconfirmed result to scheduler")
            check(second.health().recoveredResults == 1 && calls.load() == 1,
                "restart compensation does not re-execute completed business")
            check(restoredDriver.dispatch(1101, 1, 2101) && calls.load() == 1,
                "recovered pending identity remains deduplicated")
        } finally {
            second.close()
        }
    } finally {
        first.close()
        server.stop()
        removeResultTestDirectory(directory)
    }
}

/** 验证结果目录短暂不可用时停止新接收，存储恢复后补报并恢复就绪。 */
func persistentIoRecoveryChecks(): Unit {
    // server：确认结果的本地调度服务。
    let server = RuntimeTestServer()
    server.start()
    // directory：故障注入前的结果目录。
    let directory = resultTestDirectory()
    // away：仅在本用例中暂存目录的临时路径。
    let away = Path(directory.toString() + "-offline")
    // config：本地模拟身份及独占结果目录。
    let config = runtimeConfig(server.port)
    config.resultStoreDirectory = directory.toString()
    // calls：用来识别存储重试是否误执行业务的计数器。
    let calls = AtomicInt64(0)
    // client：遇到结果存储写入故障的客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            _ =>
                calls.fetchAdd(1)
                ExecuteResult.success()
        }
    )
    // driver：向本客户端下发任务的独立通道。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        rename(directory, to: away)
        check(driver.dispatch(1201, 1, 2201), "task admitted before storage failure is detected")
        awaitRuntime({=> !client.health().resultStoreHealthy && client.health().pendingPersistence == 1},
            "failed durable write is visible to health and retained in memory")
        check(!client.health().isReady && client.health().isLive, "storage outage removes readiness only")
        check(!driver.dispatch(1202, 1, 2202), "storage outage rejects new business")
        check(server.resultCount() == 0, "result cannot upload before durable commit")
        check(driver.dispatch(1201, 1, 2201), "storage outage preserves in-memory duplicate identity")
        rename(away, to: directory)
        awaitRuntime({=> client.health().resultStoreHealthy && client.metrics().pendingResults == 0},
            "restored directory is retried and acknowledged", seconds: 8)
        check(calls.load() == 1 && client.health().isReady,
            "storage recovery restores readiness without business replay")
        check(driver.dispatch(1202, 1, 2202), "recovered storage permits new work")
        awaitRuntime({=> server.result(1202) == 3}, "new task succeeds after disk recovery")
    } finally {
        if (exists(away) && !exists(directory)) {
            rename(away, to: directory)
        }
        client.close()
        server.stop()
        removeResultTestDirectory(directory)
        removeResultTestDirectory(away)
    }
}

/** 验证通信失败改变就绪状态，恢复注册不会解除人工暂停。 */
func healthCommunicationChecks(): Unit {
    // server：可以停止并在相同端口恢复的模拟调度服务。
    let server = RuntimeTestServer()
    server.start()
    // config：采用一秒心跳缩短健康状态测试等待。
    let config = runtimeConfig(server.port)
    // client：只执行普通任务的被测客户端。
    let client = SnailJobClient(config)
    client.register("work", {_ => ExecuteResult.success()})
    try {
        client.start()
        server.stop()
        awaitRuntime({=> !client.health().controlPlaneHealthy}, "heartbeat failure removes registration readiness",
            seconds: 8)
        check(client.health().isLive && !client.health().isReady, "communication outage does not mark listener dead")
        client.pause()
        server.start()
        awaitRuntime({=> client.health().controlPlaneHealthy}, "successful registration restores communication health",
            seconds: 8)
        check(client.health().isPaused && !client.health().isReady, "reconnection keeps manual pause")
        client.resume()
        check(client.health().isReady, "resume after recovery returns ready state")
    } finally {
        client.close()
        server.stop()
    }
}
