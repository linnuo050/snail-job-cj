package snailjob

/** 验证启动前、关闭后的运维 API 以及致命故障与手动暂停的状态边界。 */
func lifecycleChecks(): Unit {
    // client：尚未启动、不创建网络和磁盘资源的客户端。
    let client = SnailJobClient(ClientConfig())
    check(client.health().state == ClientState.Created && !client.health().isReady, "new client is not ready")
    check(rejects({=> client.pause()}), "cannot pause a client before start")
    check(rejects({=> client.resume()}), "cannot resume a client before start")
    check(
        rejects(
            {
                =>
                    client.drain(timeoutSeconds: -1)
                    ()
            }
        ),
        "negative drain timeout rejected"
    )
    client.close()
    check(client.health().state == ClientState.Closed && !client.health().isLive,
        "closing an unstarted client is terminal")
    check(rejects({=> client.register("work", {_ => ExecuteResult.success()})}),
        "closed client rejects executor changes")
    check(rejects({=> client.start()}), "closed client cannot start")
    // config：状态机测试独享的普通配置。
    let config = ClientConfig()
    // lifecycle：不执行网络 I/O 的生命周期控制器。
    let lifecycle = ClientLifecycle(config)
    lifecycle.beginStart()
    lifecycle.listenerBound()
    lifecycle.registered()
    lifecycle.started()
    lifecycle.pause()
    lifecycle.registered()
    check(lifecycle.paused() && !lifecycle.admissionAllowed(), "heartbeat recovery preserves manual pause")
    lifecycle.resume()
    check(lifecycle.admissionAllowed(), "resume enables healthy operational lifecycle")
    lifecycle.communicationFailed()
    check(!lifecycle.admissionAllowed(), "communication failure removes readiness")
    lifecycle.registered()
    check(lifecycle.admissionAllowed(), "registration recovery restores readiness")
    lifecycle.listenerEnded()
    check(!lifecycle.admissionAllowed() && rejects({=> lifecycle.resume()}),
        "listener failure cannot be manually resumed")
}
