package snailjob

import std.collection.{ArrayList, HashMap}
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.DateTime

/**
 * 线程安全累计计数器及有界告警合并器，业务监控回调仅在监控线程调用。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ClientTelemetry {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config: ClientConfig
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger: ClientLogger
    // acceptedTasks：成功接收的累计调度数，不表示服务端已确认结果。
    let acceptedTasks = AtomicInt64(0)
    // rejectedTasks：因身份、执行器、配置或容量拒绝调度的累计次数。
    let rejectedTasks = AtomicInt64(0)
    // duplicateDispatches：保留记录内确认身份一致的重复调度次数。
    let duplicateDispatches = AtomicInt64(0)
    // succeededTasks：进入成功终态的执行次数。
    let succeededTasks = AtomicInt64(0)
    // failedTasks：进入失败终态的执行次数。
    let failedTasks = AtomicInt64(0)
    // stoppedTasks：进入停止终态的执行次数，不表示业务函数已退出。
    let stoppedTasks = AtomicInt64(0)
    // resultReportFailures：结果上传失败或未被确认的累计次数。
    let resultReportFailures = AtomicInt64(0)
    // logReportFailures：日志上传失败或未被确认的累计次数。
    let logReportFailures = AtomicInt64(0)
    // heartbeatFailures：周期心跳或执行器同步失败的累计次数。
    let heartbeatFailures = AtomicInt64(0)
    // droppedLogs：日志缓冲预算耗尽时丢弃的新增日志数。
    let droppedLogs = AtomicInt64(0)
    // rpcConnections：成功建立 TCP 连接的累计次数。
    let rpcConnections = AtomicInt64(0)
    // rpcReconnects：各通道首次建连后再次成功建连的累计次数。
    let rpcReconnects = AtomicInt64(0)
    // rpcFailures：RPC 调用抛出异常的累计次数。
    let rpcFailures = AtomicInt64(0)
    // metricsSinkFailures：业务监控回调抛出异常的累计次数。
    let metricsSinkFailures = AtomicInt64(0)
    // alertSinkFailures：业务告警回调抛出异常的累计次数。
    let alertSinkFailures = AtomicInt64(0)
    // mutex：保护待投递告警及上次发送时间，业务回调在锁外执行。
    private let mutex = Mutex()
    // pending：按固定告警码合并的待投递说明，由本对象锁保护。
    private let pending = HashMap<String, String>()
    // deliveredAt：每个告警码上次投递的时刻，用于限频。
    private let deliveredAt = HashMap<String, DateTime>()
    // running：是否继续监控采样及告警投递循环。
    private let running = AtomicBool(false)
    // worker：当前后台任务的执行句柄。
    private var worker: ?Future<Unit> = None

    /**
     * 保存监控回调和日志配置，累计计数及告警存储使用初始值。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @param logger 负责日志过滤、脱敏和本地输出的适配器。
     */
    init(config: ClientConfig, logger: ClientLogger) {
        this.config = config
        this.logger = logger
    }

    /**
     * 按固定告警码合并说明，最多保留 32 个待投递告警码。
     * @param code SDK 定义的固定告警码。
     * @param message 当前固定告警码对应的诊断说明。
     */
    func signal(code: String, message: String): Unit {
        synchronized(mutex) {
            // 告警码由 SDK 固定定义，仍限制存储容量以避免后续扩展无限增长。
            if (pending.contains(code) || pending.size < MAX_PENDING_ALERT_CODES) {
                pending[code] = message
            }
        }
    }

    /**
     * 组合原子累计计数与运行时瞬时值，形成不可变指标快照。
     * @param activeTasks 采样时实际占用执行槽位的业务函数数。
     * @param queuedTasks 采样时等待执行的任务数。
     * @param retainedTasks 采样时保留的全部执行记录数。
     * @param pendingResults 采样时已终态但服务端尚未确认的结果数。
     * @param oldestPendingResultSeconds 采样时最老待确认结果的等待秒数。
     * @param bufferedLogs 采样时远程日志队列的条数。
     * @param bufferedLogBytes 采样时远程日志队列的编码字节占用。
     */
    func sample(activeTasks!: Int64, queuedTasks!: Int64, retainedTasks!: Int64, pendingResults!: Int64,
        oldestPendingResultSeconds!: Int64, bufferedLogs!: Int64, bufferedLogBytes!: Int64): ClientMetrics {
        return ClientMetrics(acceptedTasks: acceptedTasks.load(), rejectedTasks: rejectedTasks.load(),
            duplicateDispatches: duplicateDispatches.load(), succeededTasks: succeededTasks.load(),
            failedTasks: failedTasks.load(), stoppedTasks: stoppedTasks.load(),
            resultReportFailures: resultReportFailures.load(), logReportFailures: logReportFailures.load(),
            heartbeatFailures: heartbeatFailures.load(), droppedLogs: droppedLogs.load(),
            rpcConnections: rpcConnections.load(), rpcReconnects: rpcReconnects.load(), rpcFailures: rpcFailures.load(),
            metricsSinkFailures: metricsSinkFailures.load(), alertSinkFailures: alertSinkFailures.load(),
            activeTasks: activeTasks, queuedTasks: queuedTasks, retainedTasks: retainedTasks,
            pendingResults: pendingResults, oldestPendingResultSeconds: oldestPendingResultSeconds,
            bufferedLogs: bufferedLogs, bufferedLogBytes: bufferedLogBytes)
    }

    /**
     * 只启动一次监控线程周期采样，停止后在同一线程投递最后一次快照和告警。
     * @param sample 运行时提供的监控快照采样函数。
     */
    func start(sample: () -> ClientMetrics): Unit {
        if (!running.compareAndSwap(false, true)) {
            return
        }
        worker = spawn {
            while (running.load()) {
                publish(sample())
                for (_ in 0..(config.monitoringIntervalSeconds * BACKGROUND_POLLS_PER_SECOND)) {
                    if (!running.load()) {
                        break
                    }
                    sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
                }
            }
            // 最后一次投递仍在监控线程执行，包含关闭时结果未确认的告警。
            publish(sample())
        }
    }

    /**
     * 停止监控循环并等待最后一次回调结束，业务回调须快速返回。
     */
    func close(): Unit {
        running.store(false)
        worker?.get()
    }

    /**
     * 检测结果积压，隔离业务回调异常，并在锁外投递通过限频检查的告警。
     * @param snapshot 本次采样得到的只读指标快照。
     */
    private func publish(snapshot: ClientMetrics): Unit {
        if (snapshot.pendingResults > 0 && (snapshot.pendingResults >= config.resultBacklogAlertThreshold ||
            snapshot.oldestPendingResultSeconds >= config.resultBacklogAlertSeconds)) {
            signal("result_backlog", "Task results are awaiting server acknowledgement")
        }
        // sink：当前启用的业务回调或日志适配器。
        if (let Some(sink) <- config.metricsSink) {
            try {
                sink(snapshot)
            } catch (_: Exception) {
                metricsSinkFailures.fetchAdd(1)
                signal("metrics_sink_failed", "Client metrics callback failed")
            }
        }
        // alerts：本次通过限频检查、待在锁外投递的告警集合。
        let alerts = ArrayList<(String, String)>()
        // now：用于判断告警投递间隔的当前时刻。
        let now = DateTime.now()
        synchronized(mutex) {
            // code：SDK 定义的固定告警码。
            // message：当前固定告警码对应的诊断说明。
            for ((code, message) in pending) {
                // last：相同告警码上次进入投递批次的时刻。
                if (let Some(last) <- deliveredAt.get(code)) {
                    if (now - last < Duration.second * config.alertIntervalSeconds) {
                        continue
                    }
                }
                alerts.add((code, message))
                deliveredAt[code] = now
            }
            // code：SDK 定义的固定告警码。
            for ((code, _) in alerts) {
                pending.remove(code)
            }
        }
        // code：SDK 定义的固定告警码。
        // message：当前固定告警码对应的诊断说明。
        for ((code, message) in alerts) {
            logger.log(ClientLogLevel.Warn, "Client alert ${code}: ${message}")
            // sink：当前启用的业务回调或日志适配器。
            if (let Some(sink) <- config.alertSink) {
                try {
                    sink(ClientAlert(code, message, snapshot))
                } catch (_: Exception) {
                    alertSinkFailures.fetchAdd(1)
                    // 只输出固定诊断，业务回调异常可能包含敏感信息。
                    logger.log(ClientLogLevel.Error, "Client alert callback failed")
                }
            }
        }
    }
}
