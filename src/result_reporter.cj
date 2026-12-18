package snailjob

import stdx.encoding.json.JsonObject

/**
 * 独立于业务执行的结果投递器，失败只补报结果，不重新调用业务函数。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TaskResultReporter {
    // transport：复用控制与数据连接的 RPC 传输层。
    let transport: RpcTransport
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger: ClientLogger
    // telemetry：任务、通信及告警的监控计数器。
    let telemetry: ClientTelemetry
    /**
     * 绑定结果上传通道、日志输出器和上报监控计数器。
     * @param transport 复用控制与数据连接的 RPC 传输层。
     * @param logger 负责日志过滤、脱敏和本地输出的适配器。
     * @param telemetry 任务、通信及告警的监控计数器。
     */
    init(transport: RpcTransport, logger: ClientLogger, telemetry: ClientTelemetry) {
        this.transport = transport
        this.logger = logger
        this.telemetry = telemetry
    }
    /**
     * 逐条上传到期结果，仅收到明确 true 才标记确认，其他情况退避补报。
     * @param tasks 本轮扫描的执行记录引用快照。
     * @param running 检测结果投递循环是否仍需继续的回调，关闭后停止发起新的上传。
     */
    func flush(tasks: Array<TaskExecution>, running: () -> Bool): Unit {
        // task：当前执行记录，持有请求、上下文及结果投递状态。
        for (task in tasks) {
            if (!running()) {
                break
            }
            // payload：本次已到投递时间、尚未确认的终态结果对象。
            if (let Some(payload) <- task.dueReport()) {
                try {
                    uploadResult(payload)
                    task.acknowledge()
                    logger.write(
                        logger.record(ClientLogLevel.Info, "snailjob",
                            "Task result acknowledged: jobId=${task.request.jobId} batchId=${task.request.taskBatchId} taskId=${task.request.taskId} status=${numberField(payload, "taskStatus")}",
                            task: task.request))
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
                    task.defer()
                    telemetry.resultReportFailures.fetchAdd(1)
                    telemetry.signal("result_report_failed", "Task result upload failed; result retained for retry")
                    logger.log(ClientLogLevel.Error, "Result report retained for retry", detail: e.message)
                }
            }
        }
    }

    /**
     * 上传一条终态结果并校验确认，不在此处修改任务的确认状态。
     * @param payload 已经冻结的终态结果报文。
     * @throws IllegalStateException 服务端没有明确确认任务结果。
     * @throws Exception RPC 调用或响应解码失败。
     */
    private func uploadResult(payload: JsonObject): Unit {
        if (transport.call("/report/dispatch/result", payload).data != "true") {
            throw IllegalStateException("Server did not acknowledge task result")
        }
    }
}
