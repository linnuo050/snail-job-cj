package snailjob

import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonString, JsonValue}

/**
 * 不可变指标快照，各组件分别采样，跨组件瞬时值可能存在采样时差。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ClientMetrics {
    // acceptedTasks：成功接收的累计调度数，不表示服务端已确认结果。
    public let acceptedTasks: Int64
    // rejectedTasks：因身份、执行器、配置或容量拒绝调度的累计次数。
    public let rejectedTasks: Int64
    // duplicateDispatches：保留记录内确认身份一致的重复调度次数。
    public let duplicateDispatches: Int64
    // succeededTasks：进入成功终态的执行次数。
    public let succeededTasks: Int64
    // failedTasks：进入失败终态的执行次数。
    public let failedTasks: Int64
    // stoppedTasks：进入停止终态的执行次数，不表示业务函数已退出。
    public let stoppedTasks: Int64
    // resultReportFailures：结果上传失败或未被确认的累计次数。
    public let resultReportFailures: Int64
    // logReportFailures：日志上传失败或未被确认的累计次数。
    public let logReportFailures: Int64
    // heartbeatFailures：周期心跳或执行器同步失败的累计次数。
    public let heartbeatFailures: Int64
    // droppedLogs：日志缓冲预算耗尽时丢弃的新增日志数。
    public let droppedLogs: Int64
    // rpcConnections：成功建立 TCP 连接的累计次数。
    public let rpcConnections: Int64
    // rpcReconnects：各通道首次建连后再次成功建连的累计次数。
    public let rpcReconnects: Int64
    // rpcFailures：RPC 调用抛出异常的累计次数。
    public let rpcFailures: Int64
    // metricsSinkFailures：业务监控回调抛出异常的累计次数。
    public let metricsSinkFailures: Int64
    // alertSinkFailures：业务告警回调抛出异常的累计次数。
    public let alertSinkFailures: Int64
    // activeTasks：采样时实际占用执行槽位的业务函数数。
    public let activeTasks: Int64
    // queuedTasks：采样时等待执行的任务数。
    public let queuedTasks: Int64
    // retainedTasks：采样时保留的全部执行记录数。
    public let retainedTasks: Int64
    // pendingResults：采样时已终态但服务端尚未确认的结果数。
    public let pendingResults: Int64
    // oldestPendingResultSeconds：采样时最老待确认结果的等待秒数。
    public let oldestPendingResultSeconds: Int64
    // bufferedLogs：采样时远程日志队列的条数。
    public let bufferedLogs: Int64
    // bufferedLogBytes：采样时远程日志队列的编码字节占用。
    public let bufferedLogBytes: Int64
    // timestamp：记录生成的 Unix 毫秒时间戳。
    public let timestamp: Int64

    /**
     * 保存本轮指标数值并记录采样时间，实例构造后不可修改。
     * @param acceptedTasks 成功接收的累计调度数，不表示服务端已确认结果。
     * @param rejectedTasks 因身份、执行器、配置或容量拒绝调度的累计次数。
     * @param duplicateDispatches 保留记录内确认身份一致的重复调度次数。
     * @param succeededTasks 进入成功终态的执行次数。
     * @param failedTasks 进入失败终态的执行次数。
     * @param stoppedTasks 进入停止终态的执行次数，不表示业务函数已退出。
     * @param resultReportFailures 结果上传失败或未被确认的累计次数。
     * @param logReportFailures 日志上传失败或未被确认的累计次数。
     * @param heartbeatFailures 周期心跳或执行器同步失败的累计次数。
     * @param droppedLogs 日志缓冲预算耗尽时丢弃的新增日志数。
     * @param rpcConnections 成功建立 TCP 连接的累计次数。
     * @param rpcReconnects 各通道首次建连后再次成功建连的累计次数。
     * @param rpcFailures RPC 调用抛出异常的累计次数。
     * @param metricsSinkFailures 业务监控回调抛出异常的累计次数。
     * @param alertSinkFailures 业务告警回调抛出异常的累计次数。
     * @param activeTasks 采样时实际占用执行槽位的业务函数数。
     * @param queuedTasks 采样时等待执行的任务数。
     * @param retainedTasks 采样时保留的全部执行记录数。
     * @param pendingResults 采样时已终态但服务端尚未确认的结果数。
     * @param oldestPendingResultSeconds 采样时最老待确认结果的等待秒数。
     * @param bufferedLogs 采样时远程日志队列的条数。
     * @param bufferedLogBytes 采样时远程日志队列的编码字节占用。
     */
    init(acceptedTasks!: Int64, rejectedTasks!: Int64, duplicateDispatches!: Int64, succeededTasks!: Int64,
        failedTasks!: Int64, stoppedTasks!: Int64, resultReportFailures!: Int64, logReportFailures!: Int64,
        heartbeatFailures!: Int64, droppedLogs!: Int64, rpcConnections!: Int64, rpcReconnects!: Int64,
        rpcFailures!: Int64, metricsSinkFailures!: Int64, alertSinkFailures!: Int64, activeTasks!: Int64,
        queuedTasks!: Int64, retainedTasks!: Int64, pendingResults!: Int64, oldestPendingResultSeconds!: Int64,
        bufferedLogs!: Int64, bufferedLogBytes!: Int64) {
        this.acceptedTasks = acceptedTasks
        this.rejectedTasks = rejectedTasks
        this.duplicateDispatches = duplicateDispatches
        this.succeededTasks = succeededTasks
        this.failedTasks = failedTasks
        this.stoppedTasks = stoppedTasks
        this.resultReportFailures = resultReportFailures
        this.logReportFailures = logReportFailures
        this.heartbeatFailures = heartbeatFailures
        this.droppedLogs = droppedLogs
        this.rpcConnections = rpcConnections
        this.rpcReconnects = rpcReconnects
        this.rpcFailures = rpcFailures
        this.metricsSinkFailures = metricsSinkFailures
        this.alertSinkFailures = alertSinkFailures
        this.activeTasks = activeTasks
        this.queuedTasks = queuedTasks
        this.retainedTasks = retainedTasks
        this.pendingResults = pendingResults
        this.oldestPendingResultSeconds = oldestPendingResultSeconds
        this.bufferedLogs = bufferedLogs
        this.bufferedLogBytes = bufferedLogBytes
        timestamp = DateTime.now().toUnixTimeStamp().toMilliseconds()
    }

    /**
     * 将累计计数、瞬时指标和采样时间编码为 JSON 文本。
     */
    public func toJsonString(): String {
        return jsonObject(
            [("acceptedTasks", JsonInt(acceptedTasks)), ("rejectedTasks", JsonInt(rejectedTasks)),
                ("duplicateDispatches", JsonInt(duplicateDispatches)), ("succeededTasks", JsonInt(succeededTasks)),
                ("failedTasks", JsonInt(failedTasks)), ("stoppedTasks", JsonInt(stoppedTasks)),
                ("resultReportFailures", JsonInt(resultReportFailures)),
                ("logReportFailures", JsonInt(logReportFailures)), ("heartbeatFailures", JsonInt(heartbeatFailures)),
                ("droppedLogs", JsonInt(droppedLogs)), ("rpcConnections", JsonInt(rpcConnections)),
                ("rpcReconnects", JsonInt(rpcReconnects)), ("rpcFailures", JsonInt(rpcFailures)),
                ("metricsSinkFailures", JsonInt(metricsSinkFailures)), ("alertSinkFailures", JsonInt(alertSinkFailures)),
                ("activeTasks", JsonInt(activeTasks)), ("queuedTasks", JsonInt(queuedTasks)),
                ("retainedTasks", JsonInt(retainedTasks)), ("pendingResults", JsonInt(pendingResults)),
                ("oldestPendingResultSeconds", JsonInt(oldestPendingResultSeconds)),
                ("bufferedLogs", JsonInt(bufferedLogs)), ("bufferedLogBytes", JsonInt(bufferedLogBytes)),
                ("timestamp", JsonInt(timestamp))]).toJsonString()
    }

    /**
     * 导出 Prometheus 文本，区分累计计数和瞬时值，不附带动态任务标签。
     */
    public func toPrometheus(): String {
        // output：逐项累加的 Prometheus 文本，计数器和瞬时值使用各自类型。
        var output = ""
        output += "# TYPE snailjob_accepted_tasks_total counter\nsnailjob_accepted_tasks_total ${acceptedTasks}\n"
        output += "# TYPE snailjob_rejected_tasks_total counter\nsnailjob_rejected_tasks_total ${rejectedTasks}\n"
        output += "# TYPE snailjob_duplicate_dispatches_total counter\nsnailjob_duplicate_dispatches_total ${duplicateDispatches}\n"
        output += "# TYPE snailjob_succeeded_tasks_total counter\nsnailjob_succeeded_tasks_total ${succeededTasks}\n"
        output += "# TYPE snailjob_failed_tasks_total counter\nsnailjob_failed_tasks_total ${failedTasks}\n"
        output += "# TYPE snailjob_stopped_tasks_total counter\nsnailjob_stopped_tasks_total ${stoppedTasks}\n"
        output += "# TYPE snailjob_result_report_failures_total counter\nsnailjob_result_report_failures_total ${resultReportFailures}\n"
        output += "# TYPE snailjob_log_report_failures_total counter\nsnailjob_log_report_failures_total ${logReportFailures}\n"
        output += "# TYPE snailjob_heartbeat_failures_total counter\nsnailjob_heartbeat_failures_total ${heartbeatFailures}\n"
        output += "# TYPE snailjob_dropped_logs_total counter\nsnailjob_dropped_logs_total ${droppedLogs}\n"
        output += "# TYPE snailjob_rpc_connections_total counter\nsnailjob_rpc_connections_total ${rpcConnections}\n"
        output += "# TYPE snailjob_rpc_reconnects_total counter\nsnailjob_rpc_reconnects_total ${rpcReconnects}\n"
        output += "# TYPE snailjob_rpc_failures_total counter\nsnailjob_rpc_failures_total ${rpcFailures}\n"
        output += "# TYPE snailjob_metrics_sink_failures_total counter\nsnailjob_metrics_sink_failures_total ${metricsSinkFailures}\n"
        output += "# TYPE snailjob_alert_sink_failures_total counter\nsnailjob_alert_sink_failures_total ${alertSinkFailures}\n"
        output += "# TYPE snailjob_active_tasks gauge\nsnailjob_active_tasks ${activeTasks}\n"
        output += "# TYPE snailjob_queued_tasks gauge\nsnailjob_queued_tasks ${queuedTasks}\n"
        output += "# TYPE snailjob_retained_tasks gauge\nsnailjob_retained_tasks ${retainedTasks}\n"
        output += "# TYPE snailjob_pending_results gauge\nsnailjob_pending_results ${pendingResults}\n"
        output += "# TYPE snailjob_oldest_pending_result_seconds gauge\nsnailjob_oldest_pending_result_seconds ${oldestPendingResultSeconds}\n"
        output += "# TYPE snailjob_buffered_logs gauge\nsnailjob_buffered_logs ${bufferedLogs}\n"
        output += "# TYPE snailjob_buffered_log_bytes gauge\nsnailjob_buffered_log_bytes ${bufferedLogBytes}\n"
        return output
    }
}

/**
 * 固定告警码、说明及指标快照，不携带任务参数和认证信息。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ClientAlert {
    // code：SDK 定义的固定告警码。
    public let code: String
    // message：固定告警码对应的诊断说明，不携带业务参数和凭据。
    public let message: String
    // metrics：不包含任务参数和认证信息的指标快照。
    public let metrics: ClientMetrics

    /**
     * 保存固定告警码、诊断说明和当前指标快照。
     * @param code SDK 定义的固定告警码。
     * @param message 固定告警码对应的诊断说明，不携带业务参数和凭据。
     * @param metrics 不包含任务参数和认证信息的指标快照。
     */
    init(code: String, message: String, metrics: ClientMetrics) {
        this.code = code
        this.message = message
        this.metrics = metrics
    }

    /**
     * 将告警码、说明及关联指标快照编码为 JSON 文本。
     */
    public func toJsonString(): String {
        return jsonObject(
            [("code", JsonString(code)), ("message", JsonString(message)),
                ("metrics", JsonValue.fromStr(metrics.toJsonString()))]).toJsonString()
    }
}
