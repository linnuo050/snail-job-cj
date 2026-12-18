package snailjob

import std.collection.ArrayList
import std.sync.{AtomicBool, AtomicInt64}

/**
 * 验证启动尝试次数、失败分类、取消等待和错误信息脱敏。
 */
func startupRetryChecks(): Unit {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = ClientConfig()
    config.localLogEnabled = false
    check(config.startupMaxAttempts == 3 && config.startupRetryIntervalSeconds == 2, "startup retry defaults")
    // snapshot：当前采样得到的状态快照。
    let snapshot = config.snapshot()
    config.startupMaxAttempts = 4
    config.startupRetryIntervalSeconds = 3
    check(snapshot.startupMaxAttempts == 3 && snapshot.startupRetryIntervalSeconds == 2,
        "startup retry configuration snapshot")
    // attempts：当前操作的尝试次数或失败重试计数。
    for (attempts in [0, 101]) {
        // invalid：故意构造的非法配置或调度参数。
        let invalid = ClientConfig()
        invalid.startupMaxAttempts = attempts
        check(rejects({=> invalid.validate()}), "reject invalid startup attempt limit")
    }
    // seconds：等待时长或超时上限，单位秒。
    for (seconds in [0, 301]) {
        // invalid：故意构造的非法配置或调度参数。
        let invalid = ClientConfig()
        invalid.startupRetryIntervalSeconds = seconds
        check(rejects({=> invalid.validate()}), "reject invalid startup interval")
    }
    // policy：本用例采用的启动重试策略配置。
    let policy = ClientConfig()
    policy.localLogEnabled = false
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger = ClientLogger(policy)
    // attempts：当前操作的尝试次数或失败重试计数。
    let attempts = AtomicInt64(0)
    // waits：重试等待回调被调用的累计次数。
    let waits = ArrayList<Int64>()
    retryStartup(policy, logger, {=> false}, {
        => if (attempts.fetchAdd(1) < 2) {
            throw IllegalStateException("transient connection failure")
        }
    // 回调参数：seconds 为 等待时长或超时上限，单位秒。
    }, {seconds => waits.add(seconds)})
    check(attempts.load() == 3 && waits.size == 2 && waits[0] == 2 && waits[1] == 2,
        "transient startup failures retry to success with configured spacing")
    attempts.store(0)
    waits.clear()
    retryStartup(
        policy,
        logger,
        {=> false},
        {
            =>
                attempts.fetchAdd(1)
                ()
        },
        // 回调参数：seconds 为 等待时长或超时上限，单位秒。
        {seconds => waits.add(seconds)}
    )
    check(attempts.load() == 1 && waits.isEmpty(), "successful startup does not retry")
    attempts.store(0)
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> false},
            {
                =>
                    attempts.fetchAdd(1)
                    throw IllegalStateException("unavailable")
            },
            {_ => ()}
        )
    }) && attempts.load() == 3, "startup attempt exhaustion is bounded")
    policy.startupMaxAttempts = 1
    attempts.store(0)
    waits.clear()
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> false},
            {
                =>
                    attempts.fetchAdd(1)
                    throw IllegalStateException("unavailable")
            },
            // 回调参数：seconds 为 等待时长或超时上限，单位秒。
            {seconds => waits.add(seconds)}
        )
    }) && attempts.load() == 1 && waits.isEmpty(), "one startup attempt disables retries")
    policy.startupMaxAttempts = 3
    attempts.store(0)
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> false},
            {
                =>
                    attempts.fetchAdd(1)
                    throw RpcRejectedException("authentication rejected")
            },
            {_ => ()}
        )
    }) && attempts.load() == 1, "application rejection fails without retry")
    attempts.store(0)
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> false},
            {
                =>
                    attempts.fetchAdd(1)
                    throw IllegalArgumentException("invalid configuration")
            },
            {_ => ()}
        )
    }) && attempts.load() == 1, "invalid arguments fail without retry")
    // cancelled：协作式取消标记，业务函数须主动检查。
    let cancelled = AtomicBool(true)
    attempts.store(0)
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> cancelled.load()},
            {
                =>
                    attempts.fetchAdd(1)
                    ()
            },
            {_ => ()}
        )
    }) && attempts.load() == 0, "cancelled startup sends no attempt")
    cancelled.store(false)
    attempts.store(0)
    check(rejects({
        => retryStartup(
            policy,
            logger,
            {=> cancelled.load()},
            {
                =>
                    attempts.fetchAdd(1)
                    throw IllegalStateException("unavailable")
            },
            {_ => cancelled.store(true)}
        )
    }) && attempts.load() == 1, "closing during retry wait prevents another attempt")
    cancelled.store(false)
    check(rejects({
        => retryStartup(policy, logger, {=> cancelled.load()}, {=> cancelled.store(true)}, {_ => ()})
    }), "close wins over successful registration")
    check(rejects({=> waitStartupRetry(300, {=> true})}), "retry wait observes cancellation immediately")
    policy.startupMaxAttempts = 1
    policy.token = "private-startup-token"
    policy.logRedactedValues = ["private-startup-value"]
    // safeLogger：启用认证值脱敏的启动测试日志器。
    let safeLogger = ClientLogger(policy)
    try {
        retryStartup(policy, safeLogger, {=> false}, {
            => throw IllegalStateException("private-startup-token private-startup-value")
        }, {_ => ()})
        check(false, "expected exhausted startup error")
    } catch (e: Exception) {
        // e：当前捕获的异常，记录前须经过脱敏。
        check(
            !e.message.contains("private-startup-token") && !e.message.contains("private-startup-value") &&
                e.message.contains("[redacted]"), "startup exception redacts credentials")
    }
}
