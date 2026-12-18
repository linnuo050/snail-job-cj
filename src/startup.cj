package snailjob

/**
 * 服务端应用或认证拒绝，用于区分立即失败的拒绝和可重试通信故障。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RpcRejectedException <: Exception {
    /**
     * 保存服务端应用或认证拒绝的错误说明。
     * @param message 服务端应用或认证拒绝的错误说明。
     */
    init(message: String) {
        super(message)
    }

    /**
     * 返回启动拒绝异常的固定类型名称。
     */
    protected override func getClassName(): String {
        return "RpcRejectedException"
    }
}

/**
 * 仅重试首次心跳和注册，认证或应用拒绝立即失败，不重放业务任务。
 * @param config 客户端配置，构造客户端时复制为独立快照。
 * @param logger 负责日志过滤、脱敏和本地输出的适配器。
 * @param stopped 检测客户端是否已请求关闭的回调。
 * @param operation 需要执行的首次心跳和执行器注册操作。
 * @param wait 可中断的重试等待回调。
 * @throws IllegalStateException 启动被取消、被服务端拒绝或重试次数耗尽。
 */
func retryStartup(config: ClientConfig, logger: ClientLogger, stopped: () -> Bool, operation: () -> Unit,
    wait: (Int64) -> Unit): Unit {
    // index：当前集合元素或队列位置的索引。
    for (index in 0..config.startupMaxAttempts) {
        if (stopped()) {
            throw IllegalStateException("Client startup cancelled")
        }
        // attempt：从 1 开始的当前启动尝试序号。
        let attempt = index + 1
        try {
            operation()
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            if (stopped()) {
                throw IllegalStateException("Client startup cancelled")
            }
            // reason：已经过脱敏的启动失败说明。
            let reason = logger.sanitize(e.message)
            if (e is RpcRejectedException || e is IllegalArgumentException) {
                throw IllegalStateException("Client startup rejected: ${reason}")
            }
            if (attempt == config.startupMaxAttempts) {
                throw IllegalStateException("Client startup failed after ${attempt} attempts: ${reason}")
            }
            logger.log(ClientLogLevel.Warn,
                "Client startup attempt ${attempt}/${config.startupMaxAttempts} failed; retrying in ${config.startupRetryIntervalSeconds}s",
                detail: reason)
            wait(config.startupRetryIntervalSeconds)
            continue
        }
        if (stopped()) {
            throw IllegalStateException("Client startup cancelled")
        }
        return
    }
}

/**
 * 以短间隔检查关闭信号，使重试等待可被关闭操作打断。
 * @param seconds 可被关闭信号打断的固定重试等待秒数。
 * @param stopped 检测客户端是否已请求关闭的回调。
 * @throws IllegalStateException 等待期间收到客户端关闭信号。
 */
func waitStartupRetry(seconds: Int64, stopped: () -> Bool): Unit {
    for (_ in 0..(seconds * BACKGROUND_POLLS_PER_SECOND)) {
        if (stopped()) {
            throw IllegalStateException("Client startup cancelled")
        }
        sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
    }
    if (stopped()) {
        throw IllegalStateException("Client startup cancelled")
    }
}
