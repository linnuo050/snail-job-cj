package snailjob

import std.collection.ArrayList
import std.sync.Mutex
import std.time.DateTime
import stdx.encoding.json.{JsonArray, JsonInt, JsonString, JsonValue}

/**
 * 远程日志队列条数和编码字节占用的采样结果。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class LogBufferStats {
    // count：日志队列当前条数。
    let count: Int64
    // bytes：日志队列编码后占用的字节数。
    let bytes: Int64
    /**
     * 保存同一锁内采样到的日志队列条数和字节占用。
     * @param count 日志队列当前条数。
     * @param bytes 日志队列编码后占用的字节数。
     */
    init(count: Int64, bytes: Int64) {
        this.count = count
        this.bytes = bytes
    }
}

/**
 * 支持并发写入的有界日志队列，由单个上传线程投递，确认失败时保留原队列前缀。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RemoteLogBuffer {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config: ClientConfig
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger: ClientLogger
    // telemetry：任务、通信及告警的监控计数器。
    let telemetry: ClientTelemetry
    // mutex：保护日志队列和字节预算，网络上传与本地回调在锁外执行。
    private let mutex = Mutex()
    // entries：按接收顺序缓存、明确确认后才删除的远程日志。
    private let entries = ArrayList<JsonValue>()
    // bytes：日志队列编码后占用的字节数。
    private var bytes: Int64 = 0
    // attempts：仅由日志上传线程更新的连续失败次数，用于退避。
    private var attempts: Int64 = 0
    // nextReport：仅由日志上传线程维护的下次允许投递时刻。
    private var nextReport = DateTime.now()

    /**
     * 绑定日志配置、脱敏输出器及监控计数器，队列和退避状态使用初始值。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @param logger 负责日志过滤、脱敏和本地输出的适配器。
     * @param telemetry 任务、通信及告警的监控计数器。
     */
    init(config: ClientConfig, logger: ClientLogger, telemetry: ClientTelemetry) {
        this.config = config
        this.logger = logger
        this.telemetry = telemetry
    }
    /**
     * 在锁内采样日志队列条数和编码字节占用。
     */
    func stats(): LogBufferStats {
        synchronized(mutex) {
            return LogBufferStats(entries.size, bytes)
        }
    }
    /**
     * 在锁内检查远程日志队列是否已排空。
     */
    func empty(): Bool {
        synchronized(mutex) {
            return entries.isEmpty()
        }
    }

    /**
     * 独立过滤本地及远程日志，远程记录在预算内入队，容量不足时丢弃新增记录。
     * @param request 需要附加到日志中的任务身份请求。
     * @param level 调用方传入的日志级别名称。
     * @param message 本条任务日志的消息文本。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     * @param detail 日志异常详情或补充说明。
     */
    func write(request: DispatchRequest, level: String, message: String, location!: String = "", detail!: String = ""): Unit {
        // severity：由文本解析出的日志严重程度。
        let severity = ClientLogLevel.parse(level)
        if (!logger.localEnabled(severity) && !logger.remoteEnabled(severity)) {
            return
        }
        // record：经过级别过滤、脱敏和截断的任务日志。
        let record = logger.record(severity, request.executorInfo, message, location: location, detail: detail,
            task: request)
        logger.write(record)
        if (!logger.remoteEnabled(severity)) {
            return
        }
        // fields：服务端要求的日志字段列表。
        let fields = ArrayList<JsonValue>()
        // name：本条日志协议字段的名称。
        // value：本条日志协议字段的字符串值。
        for ((name, value) in [("time_stamp", record.timestamp.toString()), ("level", severity.name()),
                ("thread", "cangjie-${Thread.currentThread.id}"), ("message", record.message),
                ("location", record.location), ("throwable", record.detail), ("logger", record.logger),
                ("host", config.advertiseHost), ("port", config.port.toString())]) {
            fields.add(jsonObject([("name", JsonString(name)), ("value", JsonString(value))]))
        }
        // entry：附带任务身份及日志字段的远程上传对象。
        let entry = jsonObject(
            [("logType", JsonString("JOB")), ("namespaceId", JsonString(config.namespaceId)),
                ("groupName", JsonString(config.groupName)), ("realTime", JsonInt(record.timestamp)),
                ("jobId", JsonInt(request.jobId)), ("taskBatchId", JsonInt(request.taskBatchId)),
                ("taskId", JsonInt(request.taskId)), ("fieldList", JsonArray(fields))])
        // size：当前日志对象编码后的字节数，用于预算校验。
        let size = entry.toJsonString().size
        // dropped：新增日志是否因缓冲预算耗尽而被丢弃。
        let dropped = synchronized(mutex) {
            if (entries.size < config.maxBufferedLogs && bytes + size <= config.maxBufferedLogBytes) {
                entries.add(entry)
                bytes += size
                false
            } else {
                true
            }
        }
        if (dropped) {
            telemetry.droppedLogs.fetchAdd(1)
            telemetry.signal("remote_logs_dropped", "Remote log queue capacity reached; new entries were dropped")
        }
    }

    /**
     * 最多复制 32 条队列前缀并在锁外上传，明确确认后才移除记录和扣减预算。
     * @param transport 复用控制与数据连接的 RPC 传输层。
     */
    func flush(transport: RpcTransport): Unit {
        if (DateTime.now() < nextReport) {
            return
        }
        // batch：本次从队列前缀复制出的至多 32 条日志。
        let batch = ArrayList<JsonValue>()
        // batchBytes：本批日志的编码字节数，确认后从预算扣除。
        var batchBytes: Int64 = 0
        synchronized(mutex) {
            // index：本轮上传前缀在日志队列中的索引。
            for (index in 0..min(entries.size, REMOTE_LOG_BATCH_SIZE)) {
                batch.add(entries[index])
                batchBytes += entries[index].toJsonString().size
            }
        }
        if (batch.isEmpty()) {
            return
        }
        try {
            uploadBatch(transport, JsonArray(batch))
            attempts = 0
            synchronized(mutex) {
                entries.remove(0..batch.size)
                bytes -= batchBytes
            }
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            attempts++
            nextReport = DateTime.now() + Duration.second * min(attempts * REPORT_RETRY_STEP_SECONDS,
                REPORT_RETRY_MAX_SECONDS)
            telemetry.logReportFailures.fetchAdd(1)
            telemetry.signal("log_report_failed", "Remote log upload failed; queued entries retained")
            logger.log(ClientLogLevel.Error, "Remote logs retained for retry", detail: e.message)
        }
    }

    /**
     * 上传日志批次并要求明确确认，失败由上传循环保留队列并退避。
     * @param transport 本次日志上传使用的 RPC 传输层。
     * @param batch 从日志队列前缀复制出的批次。
     * @throws IllegalStateException 服务端没有明确确认日志批次。
     * @throws Exception RPC 调用或响应解码失败。
     */
    private func uploadBatch(transport: RpcTransport, batch: JsonArray): Unit {
        if (transport.call("/batch/server/report/log", batch).data != "true") {
            throw IllegalStateException("Server did not acknowledge remote logs")
        }
    }
}
