package snailjob

import std.sync.{AtomicBool, AtomicInt64}

/**
 * 依次运行队列、隔离、监控、恢复、记录保留和关闭告警测试。
 */
func runtimeBehaviorChecks(): Unit {
    runtimeQueueChecks()
    runtimeIsolationChecks()
    runtimeRetentionChecks()
    runtimeMonitoringChecks()
    runtimeRecoveryChecks()
    runtimeShutdownAlertChecks()
}

/**
 * 验证有界排队、重复请求、排队取消与超时及实际退出。
 */
func runtimeQueueChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.maxConcurrentTasks = 1
    config.maxConcurrentPerJob = 1
    config.maxQueuedTasks = 2
    config.maxQueuedTasksPerJob = 2
    // gate：控制测试业务继续运行或退出的原子门闩。
    let gate = AtomicBool(false)
    // calls：测试业务函数实际被调用的次数。
    let calls = AtomicInt64(0)
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                calls.fetchAdd(1)
                while (!gate.load()) {
                    sleep(Duration.millisecond * 10)
                }
                ctx.checkCancellation()
                ExecuteResult.success()
        }
    )
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(1, 1, 101), "running task accepted over gRPC")
        awaitRuntime({=> calls.load() == 1}, "first business handler starts")
        check(driver.dispatch(2, 1, 102, timeout: 1), "waiting task accepted over gRPC")
        check(driver.dispatch(3, 1, 103), "second waiting task accepted")
        check(driver.dispatch(3, 1, 103), "duplicate queued dispatch is acknowledged without another queue slot")
        check(!driver.dispatch(4, 2, 201), "full global queue rejects new dispatch")
        check(driver.dispatch(1, 1, 101), "duplicate running dispatch is acknowledged")
        check(!driver.dispatch(1, 1, 101, parallel: 2), "conflicting duplicate is rejected")
        // snapshot：当前采样得到的状态快照。
        let snapshot = client.metrics()
        check(
            snapshot.activeTasks == 1 && snapshot.queuedTasks == 2 && snapshot.acceptedTasks == 3 &&
                snapshot.rejectedTasks == 2 && snapshot.duplicateDispatches == 2,
            "admission metrics reflect active, queued, rejected and duplicate requests")
        check(driver.stop(103), "queued batch stop acknowledged")
        awaitRuntime({=> server.result(3) == 5}, "stopped queued task is reported without executing")
        awaitRuntime({=> server.result(2) == 5}, "queued task deadline includes queue wait")
        check(calls.load() == 1 && client.metrics().queuedTasks == 0,
            "cancelled and timed-out queue entries never invoke business code")
        check(driver.dispatch(5, 2, 202), "queue accepts another job after queued cancellation")
        check(driver.stop(101), "running batch stop acknowledged")
        awaitRuntime({=> server.result(1) == 5}, "running cancellation reports stopped state")
        check(client.metrics().activeTasks == 1 && client.metrics().queuedTasks == 1 && calls.load() == 1,
            "uncooperative stopped handler retains its execution slot")
        gate.store(true)
        awaitRuntime({=> server.result(5) == 3 && client.metrics().activeTasks == 0},
            "waiting job proceeds after actual worker exit")
        check(calls.load() == 2 && client.metrics().stoppedTasks == 3 && client.metrics().succeededTasks == 1,
            "terminal metrics count each task once")
    } finally {
        gate.store(true)
        driver.close()
        client.close()
        server.stop()
    }
}

/**
 * 验证实例、任务和批次限额，受限任务不阻塞其他可执行任务。
 */
func runtimeIsolationChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.maxConcurrentTasks = 4
    config.maxConcurrentPerJob = 2
    config.maxQueuedTasks = 1
    config.maxQueuedTasksPerJob = 1
    config.resultRetentionSeconds = 1
    // gate：控制测试业务继续运行或退出的原子门闩。
    let gate = AtomicBool(false)
    // slowCalls：慢执行器实际进入业务函数的次数。
    let slowCalls = AtomicInt64(0)
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                if (ctx.jobId == 1) {
                    slowCalls.fetchAdd(1)
                    while (!gate.load()) {
                        ctx.checkCancellation()
                        sleep(Duration.millisecond * 10)
                    }
                }
                ExecuteResult.success()
        }
    )
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(10, 1, 110) && driver.dispatch(11, 1, 111) && driver.dispatch(12, 1, 112),
            "one job fills its active quota and bounded queue")
        awaitRuntime({=> slowCalls.load() == 2}, "per-job execution cap is applied")
        check(!driver.dispatch(13, 1, 113), "one job cannot exceed its queue budget")
        check(driver.dispatch(14, 2, 210), "another eligible job bypasses blocked queue entries")
        awaitRuntime({=> server.result(14) == 3}, "another job completes while the slow job remains blocked")
        check(client.metrics().activeTasks == 2 && client.metrics().queuedTasks == 1 && slowCalls.load() == 2,
            "job isolation leaves capacity for unrelated work")
        gate.store(true)
        awaitRuntime({=> server.resultCount() == 4 && client.metrics().activeTasks == 0},
            "all admitted isolated tasks complete")
        awaitRuntime({=> client.metrics().retainedTasks == 0}, "confirmed exited task records expire")
    } finally {
        gate.store(true)
        driver.close()
        client.close()
        server.stop()
    }
}

/**
 * 验证指标、积压、日志丢弃、回调异常隔离和凭据保护。
 */
func runtimeMonitoringChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.rejectResults.store(true)
    server.rejectLogs.store(true)
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.remoteLogEnabled = true
    config.maxBufferedLogs = 2
    config.maxBufferedLogBytes = 1024
    config.resultBacklogAlertThreshold = 1
    config.resultBacklogAlertSeconds = 1
    // metricsCalls：业务监控回调的调用次数。
    let metricsCalls = AtomicInt64(0)
    // dropAlerts：收到日志丢弃告警的累计次数。
    let dropAlerts = AtomicInt64(0)
    // backlogAlert：是否收到结果积压告警的原子标记。
    let backlogAlert = AtomicBool(false)
    // credentialsExposed：测试回调内容是否出现认证凭据的检测标记。
    let credentialsExposed = AtomicBool(false)
    // calls：测试业务函数实际被调用的次数。
    let calls = AtomicInt64(0)
    config.metricsSink = Some(
        {
            // snapshot：当前采样得到的状态快照。
            snapshot =>
                metricsCalls.fetchAdd(1)
                if (snapshot.toJsonString().contains(config.token) || snapshot.toPrometheus().contains(config.token)) {
                    credentialsExposed.store(true)
                }
                throw IllegalStateException("private callback exception")
        }
    )
    config.alertSink = Some(
        {
            // alert：当前监控回调收到的固定告警码及快照。
            alert =>
                if (alert.code == "result_backlog") {
                    backlogAlert.store(true)
                }
                if (alert.code == "remote_logs_dropped") {
                    dropAlerts.fetchAdd(1)
                }
                if (alert.toJsonString().contains(config.token)) {
                    credentialsExposed.store(true)
                }
                throw IllegalStateException("private callback exception")
        }
    )
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                calls.fetchAdd(1)
                for (_ in 0..30) {
                    ctx.info("bounded log test")
                }
                ExecuteResult.success()
        }
    )
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(20, 1, 120), "monitoring test task admitted")
        awaitRuntime({=> client.metrics().pendingResults == 1 && client.metrics().resultReportFailures > 0},
            "negative result acknowledgement retains pending result")
        awaitRuntime({
            => metricsCalls.load() >= 2 && backlogAlert.load() && dropAlerts.load() > 0 &&
                client.metrics().alertSinkFailures > 0
        }, "monitor callbacks observe backlog and log loss despite callback exceptions")
        // snapshot：当前采样得到的状态快照。
        let snapshot = client.metrics()
        check(snapshot.bufferedLogs <= 2 && snapshot.bufferedLogBytes <= 1024 && snapshot.droppedLogs > 0,
            "log count and byte budgets remain bounded")
        check(
            snapshot.metricsSinkFailures >= 2 && !credentialsExposed.load() && snapshot
                .toPrometheus()
                .contains("# TYPE snailjob_accepted_tasks_total counter"),
            "metric exports are typed and callbacks receive no credentials")
        check(dropAlerts.load() < snapshot.droppedLogs, "repeated log loss alerts are coalesced and throttled")
        server.rejectResults.store(false)
        server.rejectLogs.store(false)
        awaitRuntime(
            {=> server.result(20) == 3 && client.metrics().pendingResults == 0 && client.metrics().bufferedLogs == 0},
            "result and log backlogs recover after server acknowledgement resumes", seconds: 20)
        check(calls.load() == 1, "failed uploads and callback exceptions never replay business code")
    } finally {
        driver.close()
        client.close()
        server.stop()
    }
}

/**
 * 模拟本地服务端停止后恢复，验证结果补报与连接重建。
 */
func runtimeRecoveryChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.resultBacklogAlertThreshold = 1
    // calls：测试业务函数实际被调用的次数。
    let calls = AtomicInt64(0)
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            _ =>
                calls.fetchAdd(1)
                ExecuteResult.success()
        }
    )
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(30, 1, 130), "pre-restart task admitted")
        awaitRuntime({=> server.result(30) == 3}, "pre-restart result acknowledged")
        server.stop()
        check(driver.dispatch(31, 2, 230), "client can execute accepted work during scheduler outage")
        awaitRuntime({=> client.metrics().pendingResults == 1 && client.metrics().heartbeatFailures > 0},
            "scheduler outage is observable through pending results and heartbeat failure")
        server.start()
        awaitRuntime({=> server.result(31) == 3 && client.metrics().pendingResults == 0 && server.heartbeats.load() >= 2},
            "persistent channels recover after actual server restart", seconds: 25)
        check(calls.load() == 2 && client.metrics().rpcReconnects > 0,
            "server restart reconnects without business replay")
        check(driver.dispatch(31, 2, 230), "repeated acknowledged dispatch remains idempotent after reconnect")
        check(calls.load() == 2 && client.metrics().duplicateDispatches == 1,
            "retained dispatch identity survives transport reconnect")
    } finally {
        driver.close()
        client.close()
        server.stop()
    }
}

/**
 * 验证记录容量，以及确认、退出和终态保留时间共同约束清理。
 */
func runtimeRetentionChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.maxConcurrentTasks = 1
    config.maxRetainedTasks = 2
    config.resultRetentionSeconds = 2
    // calls：测试业务函数实际被调用的次数。
    let calls = AtomicInt64(0)
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register(
        "work",
        {
            _ =>
                calls.fetchAdd(1)
                ExecuteResult.success()
        }
    )
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(40, 1, 140) && driver.dispatch(41, 2, 240), "record capacity test admits two tasks")
        awaitRuntime({=> server.resultCount() == 2 && client.metrics().activeTasks == 0},
            "record capacity test tasks finish")
        check(!driver.dispatch(42, 3, 340) && client.metrics().retainedTasks == 2,
            "retained-state capacity rejects admission without evicting deduplication records")
        check(driver.dispatch(40, 1, 140) && calls.load() == 2,
            "duplicate remains acknowledged when record capacity is full")
        awaitRuntime({=> client.metrics().retainedTasks == 0}, "expired confirmed records release retained capacity")
        check(driver.dispatch(42, 3, 340), "admission resumes after retained records expire")
        awaitRuntime({=> server.result(42) == 3}, "task admitted after record expiry completes")
    } finally {
        driver.close()
        client.close()
        server.stop()
    }
}

/**
 * 验证关闭后仍有未确认结果时发出告警。
 */
func runtimeShutdownAlertChecks(): Unit {
    // server：接收回调的监听服务或本地模拟服务端。
    let server = RuntimeTestServer()
    server.rejectResults.store(true)
    server.start()
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = runtimeConfig(server.port)
    config.shutdownGraceSeconds = 0
    // notified：是否收到预期故障或关闭告警的测试标记。
    let notified = AtomicBool(false)
    config.alertSink = Some({
        alert => if (alert.code == "shutdown_unreported") {
            notified.store(true)
        }
    })
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register("work", {_ => ExecuteResult.success()})
    // driver：通过真实 HTTP/2 发送调度的测试驱动。
    let driver = RuntimeDriver(config)
    try {
        client.start()
        check(driver.dispatch(50, 1, 150), "shutdown alert task admitted")
        awaitRuntime({=> client.metrics().pendingResults == 1}, "shutdown test has an unacknowledged result")
        client.close()
        check(notified.load() && client.metrics().pendingResults == 1,
            "shutdown pending-result alert is delivered before monitor joins")
    } finally {
        driver.close()
        client.close()
        server.stop()
    }
}
