package snailjob

import std.collection.{ArrayList, HashMap}
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.DateTime

/**
 * 通过原子比较交换更新峰值，避免并发采样丢失较大值。
 * @param peak 通过原子比较交换更新的实际业务并发峰值。
 * @param value 当前待处理、编码或比较的字段值。
 */
func updateRuntimePeak(peak: AtomicInt64, value: Int64): Unit {
    // previous：更新峰值前读取的原子计数器值。
    var previous = peak.load()
    while (value > previous) {
        if (peak.compareAndSwap(previous, value)) {
            return
        }
        previous = peak.load()
    }
}

/**
 * 在本地模拟服务上执行 2,000 任务、24 路真实入站 RPC 及负载期间模拟重启。
 */
func runtimeStressChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.maxConcurrentTasks = 16
    config.maxConcurrentPerJob = 4
    config.maxConcurrentPerBatch = 4
    config.maxQueuedTasks = 256
    config.maxQueuedTasksPerJob = 64
    config.rpcTimeoutSeconds = 1
    // active：实际占用执行槽位的数量。
    let active = AtomicInt64(0)
    // peak：通过原子比较交换更新的实际业务并发峰值。
    let peak = AtomicInt64(0)
    // peakQueue：监控采样观察到的等待队列峰值。
    let peakQueue = AtomicInt64(0)
    // peakPending：监控采样观察到的待确认结果峰值。
    let peakPending = AtomicInt64(0)
    // calls：测试业务函数实际被调用的次数。
    let calls = AtomicInt64(0)
    // failures：测试请求失败或重试耗尽的累计次数。
    let failures = AtomicInt64(0)
    // violations：检测到全局或单任务并发超限的累计次数。
    let violations = AtomicInt64(0)
    // faultRan：负载期间是否已执行模拟服务端重启。
    let faultRan = AtomicBool(false)
    // stopFault：在测试结束时阻止尚未开始的故障注入。
    let stopFault = AtomicBool(false)
    // mutex：保护本对象共享状态的互斥锁。
    let mutex = Mutex()
    // perJob：按任务标识统计的实际业务并发数量。
    let perJob = HashMap<Int64, Int64>()
    // executions：各任务业务执行次数，用于检查重复执行。
    let executions = HashMap<Int64, Int64>()
    config.metricsSink = Some(
        {
            // snapshot：当前采样得到的状态快照。
            snapshot =>
                updateRuntimePeak(peakQueue, snapshot.queuedTasks)
                updateRuntimePeak(peakPending, snapshot.pendingResults)
        }
    )
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                // current：递增后实际同时执行的业务函数数量。
                let current = active.fetchAdd(1) + 1
                updateRuntimePeak(peak, current)
                synchronized(mutex) {
                    perJob[ctx.jobId] = (perJob.get(ctx.jobId) ?? 0) + 1
                    executions[ctx.taskId] = (executions.get(ctx.taskId) ?? 0) + 1
                    if (perJob[ctx.jobId] > 4 || current > 16) {
                        violations.fetchAdd(1)
                    }
                }
                calls.fetchAdd(1)
                try {
                    ctx.checkCancellation()
                    sleep(Duration.millisecond * 20)
                    ctx.checkCancellation()
                    ExecuteResult.success()
                } finally {
                    synchronized(mutex) {
                        perJob[ctx.jobId] = perJob[ctx.jobId] - 1
                    }
                    active.fetchAdd(-1)
                }
        }
    )
    client.start()
    // began：测试开始时刻，用于计算总耗时或关闭延迟。
    let began = DateTime.now()
    // restarter：达到指定业务调用数后模拟服务端重启的后台任务。
    let restarter = spawn {
        while (calls.load() < 500 && !stopFault.load()) {
            sleep(Duration.millisecond * 10)
        }
        if (!stopFault.load()) {
            server.stop()
            sleep(Duration.millisecond * 1500)
            server.start()
            faultRan.store(true)
        }
    }
    // drivers：并发测试驱动的后台执行句柄集合。
    let drivers = ArrayList<Future<Unit>>()
    try {
        // workerId：压测驱动序号，用于分配互不重叠的任务。
        for (workerId in 0..24) {
            drivers.add(spawn {
                // driver：通过真实 HTTP/2 发送调度的测试驱动。
                let driver = RuntimeDriver(config)
                try {
                    // offset：protobuf 读取游标或当前驱动的任务偏移。
                    for (offset in 0..84) {
                        // ordinal：各并发驱动共同分配的零起始任务序号。
                        let ordinal = workerId + offset * 24
                        if (ordinal >= 2000) {
                            break
                        }
                        // id：本用例生成的唯一任务标识。
                        let id = ordinal + 10000
                        // job：当前任务的名额统计或压测任务标识。
                        let job = ordinal % 16 + 1
                        // admitted：当前测试任务是否已被客户端成功接收。
                        var admitted = false
                        for (_ in 0..500) {
                            if (driver.dispatch(id, job, 100000 + job, parallel: 4, timeout: 120)) {
                                admitted = true
                                break
                            }
                            sleep(Duration.millisecond * 10)
                        }
                        if (!admitted) {
                            failures.fetchAdd(1)
                        }
                        if (admitted && ordinal % 100 == 0 &&
                            !driver.dispatch(id, job, 100000 + job, parallel: 4, timeout: 120)) {
                            failures.fetchAdd(1)
                        }
                    }
                } catch (_: Exception) {
                    failures.fetchAdd(1)
                    ()
                } finally {
                    driver.close()
                }
            })
        }
        // driver：通过真实 HTTP/2 发送调度的测试驱动。
        for (driver in drivers) {
            driver.get()
        }
        if (calls.load() < 500) {
            stopFault.store(true)
        }
        restarter.get()
        check(failures.load() == 0 && faultRan.load(),
            "2,000-task admission completes across 24 drivers and scheduler restart")
        awaitRuntime(
            {=> server.resultCount() == 2000 && client.metrics().pendingResults == 0 && client.metrics().activeTasks == 0},
            "all 2,000 task results are confirmed after restart", seconds: 120)
        // snapshot：当前采样得到的状态快照。
        let snapshot = client.metrics()
        check(
            snapshot.acceptedTasks == 2000 && snapshot.succeededTasks == 2000 && snapshot.failedTasks == 0 &&
                snapshot.stoppedTasks == 0, "large acceptance run reconciles all task outcomes")
        check(calls.load() == 2000 && executions.size == 2000 && violations.load() == 0 && peak.load() > 1 &&
            peak.load() <= 16, "global and per-job quotas hold without duplicate business execution")
        // once：所有业务任务是否均只执行一次的汇总标记。
        var once = true
        synchronized(mutex) {
            // count：当前元素数量或本轮读取的字节数。
            for (count in executions.values()) {
                if (count != 1) {
                    once = false
                }
            }
        }
        check(once && snapshot.duplicateDispatches >= 20,
            "repeated RPCs execute each business task exactly once within retention")
        check(peakQueue.load() <= 256 && snapshot.queuedTasks == 0 && snapshot.rpcReconnects > 0,
            "queue stays bounded and both execution and transport recover")
        // milliseconds：本轮负载测试实际耗时，单位毫秒。
        let milliseconds = max(1, (DateTime.now() - began).toMilliseconds())
        println(
            "Acceptance profile: tasks=2000 drivers=24 slots=16 durationMs=${milliseconds} tasksPerSecond=${2000000 / milliseconds} peakActive=${peak.load()} sampledPeakQueue=${peakQueue.load()} sampledPeakPending=${peakPending.load()} rejectedRpc=${snapshot.rejectedTasks} reconnects=${snapshot.rpcReconnects}")
    } finally {
        stopFault.store(true)
        // driver：通过真实 HTTP/2 发送调度的测试驱动。
        for (driver in drivers) {
            driver.get()
        }
        restarter.get()
        client.close()
        server.stop()
    }
}
