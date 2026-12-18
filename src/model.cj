package snailjob

import std.sync.AtomicBool
import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonNull, JsonObject, JsonString, JsonValue}

/**
 * 业务执行返回值。业务成功标记、任务终态和 RPC 上传确认具有不同语义。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ExecuteResult {
    // succeeded：业务成功标记，与 RPC 上传确认分别表示。
    public let succeeded: Bool
    // message：业务执行结果的说明文本。
    public let message: String
    // result：业务返回的 JSON 值，稍后由运行时冻结并上传。
    public let result: JsonValue

    /**
     * 保存业务成功标记、说明及可序列化 JSON 返回值。
     * @param succeeded 业务成功标记，与 RPC 上传确认分别表示。
     * @param message 业务执行结果的说明文本。
     * @param result 业务返回的 JSON 值，稍后由运行时冻结并上传。
     */
    public init(succeeded: Bool, message: String, result!: JsonValue = JsonNull()) {
        this.succeeded = succeeded
        this.message = message
        this.result = result
    }

    /**
     * 构造业务成功返回值，可附带 JSON 结果。
     * @param message 业务执行结果的说明文本。
     * @param result 业务返回的 JSON 值，稍后由运行时冻结并上传。
     */
    public static func success(message!: String = "Task completed", result!: JsonValue = JsonNull()): ExecuteResult {
        return ExecuteResult(true, message, result: result)
    }

    /**
     * 构造业务失败返回值，后续重试由服务端任务策略决定。
     * @param message 业务执行结果的说明文本。
     */
    public static func failure(message: String): ExecuteResult {
        return ExecuteResult(false, message)
    }

    /**
     * 按服务端约定编码业务状态、说明和返回结果。
     */
    func toJson(): JsonObject {
        return jsonObject(
            [("status", JsonInt(if (succeeded) {
                    EXECUTE_RESULT_SUCCESS
                } else {
                    EXECUTE_RESULT_FAILURE
                })), ("message", JsonString(message)), ("result", result)])
    }
}

/**
 * 已经校验任务身份的调度请求，保留原始字段用于去重比较和结果上报。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class DispatchRequest {
    // raw：保留完整协议字段的原始 JSON 请求。
    let raw: JsonObject
    // jobId：服务端任务标识，使用 64 位整数保持精度。
    let jobId: Int64
    // taskBatchId：本次调度的批次标识。
    let taskBatchId: Int64
    // taskId：批次内的任务执行标识。
    let taskId: Int64
    // taskType：任务类型，1 集群、2 广播、3 静态分片。
    let taskType: Int64
    // executorInfo：服务端指定的业务执行器名称。
    let executorInfo: String
    // parallelNum：服务端批次并发数，解析时至少归一为 1。
    let parallelNum: Int64
    // timeoutSeconds：服务端配置的执行超时，单位秒。
    let timeoutSeconds: Int64
    // key：包含批次、任务、重试次数及重试场景的去重键。
    let key: String

    /**
     * 解析任务身份、超时和并发字段，生成重试身份去重键，并拒绝缺失或非法字段。
     * @param raw 保留完整协议字段的原始 JSON 请求。
     * @throws IllegalArgumentException 任务身份、执行器、超时或协议字段类型非法。
     */
    init(raw: JsonObject) {
        this.raw = raw
        jobId = numberField(raw, "jobId")
        taskBatchId = numberField(raw, "taskBatchId")
        taskId = numberField(raw, "taskId")
        taskType = numberField(raw, "taskType")
        executorInfo = textField(raw, "executorInfo")
        timeoutSeconds = numberField(raw, "executorTimeout")
        parallelNum = max(1, numberField(raw, "parallelNum", fallback: 1))
        key = "${taskBatchId}:${taskId}:${numberField(raw, "retryCount")}:${numberField(raw, "retryScene")}"
        if (jobId <= 0 || taskBatchId <= 0 || taskId <= 0 || timeoutSeconds <= 0 || executorInfo.isEmpty()) {
            throw IllegalArgumentException("Missing or invalid task identity, executor or timeout")
        }
    }
}

/**
 * 每次执行独享的业务上下文，提供参数、日志和协作式取消，不在不同任务间共享。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class JobContext {
    // jobId：服务端任务标识，使用 64 位整数保持精度。
    public let jobId: Int64
    // taskBatchId：本次调度的批次标识。
    public let taskBatchId: Int64
    // taskId：批次内的任务执行标识。
    public let taskId: Int64
    // executorInfo：服务端指定的业务执行器名称。
    public let executorInfo: String
    // jobParams：服务端下发的业务参数，业务须检查 JSON 类型。
    public let jobParams: JsonValue
    // shardingIndex：静态分片索引，从 0 开始。
    public let shardingIndex: Int64
    // shardingTotal：静态分片总数，普通任务可能为 0。
    public let shardingTotal: Int64
    // retryCount：服务端下发的重试次数，用于区分合法重试。
    public let retryCount: Int64
    // cancelled：协作式取消标记，业务函数须主动检查。
    private let cancelled = AtomicBool(false)
    // deadline：从接收任务时计算的截止时间，包含排队时间。
    private let deadline: DateTime
    // logSink：绑定本次任务身份的日志回调。
    private let logSink: (String, String, String, String) -> Unit

    /**
     * 复制任务身份与分片字段，绑定日志回调，解析业务参数并计算包含排队时间的截止时间。
     * @param request 本次任务已解析的服务端调度请求。
     * @param logSink 绑定本次任务身份的日志回调。
     */
    init(request: DispatchRequest, logSink: (String, String, String, String) -> Unit) {
        jobId = request.jobId
        taskBatchId = request.taskBatchId
        taskId = request.taskId
        executorInfo = request.executorInfo
        shardingIndex = numberField(request.raw, "shardingIndex")
        shardingTotal = numberField(request.raw, "shardingTotal")
        retryCount = numberField(request.raw, "retryCount")
        deadline = DateTime.now() + Duration.second * request.timeoutSeconds
        this.logSink = logSink
        // args：服务端 argsStr 字段的原始参数包装文本。
        let args = textField(request.raw, "argsStr")
        jobParams = if (args.isEmpty()) {
            JsonNull()
        } else {
            try {
                // holder：服务端参数包装对象，兼容两种业务参数字段命名。
                let holder = objectValue(JsonValue.fromStr(args))
                holder.get("jobParams") ?? holder.get("job_params") ?? JsonString(args)
            } catch (_: Exception) {
                JsonString(args)
            }
        }
    }

    /**
     * 检查主动取消标记或任务截止时间是否已到。
     * @return 主动取消或达到截止时间时返回 true。
     */
    public func isCancelled(): Bool {
        return cancelled.load() || DateTime.now() >= deadline
    }
    /**
     * 取消或超时时抛出异常，供业务在每个可中断步骤前调用。
     * @throws IllegalStateException 任务已收到取消信号或达到执行截止时间。
     */
    public func checkCancellation(): Unit {
        if (isCancelled()) {
            throw IllegalStateException("Task cancelled or timed out")
        }
    }
    /**
     * 记录带任务身份的日志，位置由业务显式传入，不因输出错误日志而改变任务结果。
     * @param level 日志严重程度。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     * @param detail 日志异常详情或补充说明。
     */
    public func log(level: ClientLogLevel, message: String, location!: String = "", detail!: String = ""): Unit {
        logSink(level.name(), message, location, detail)
    }
    /**
     * 记录 TRACE 级别任务日志。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     */
    public func trace(message: String, location!: String = ""): Unit {
        log(ClientLogLevel.Trace, message, location: location)
    }
    /**
     * 记录 DEBUG 级别任务日志。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     */
    public func debug(message: String, location!: String = ""): Unit {
        log(ClientLogLevel.Debug, message, location: location)
    }
    /**
     * 记录 INFO 级别任务日志。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     */
    public func info(message: String, location!: String = ""): Unit {
        log(ClientLogLevel.Info, message, location: location)
    }
    /**
     * 记录 WARN 级别任务日志。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     */
    public func warn(message: String, location!: String = ""): Unit {
        log(ClientLogLevel.Warn, message, location: location)
    }
    /**
     * 记录 ERROR 级别任务日志，日志本身不会改变业务结果。
     * @param message 需要输出的任务日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     * @param detail 日志异常详情或补充说明。
     */
    public func error(message: String, location!: String = "", detail!: String = ""): Unit {
        log(ClientLogLevel.Error, message, location: location, detail: detail)
    }
    /**
     * 设置协作式取消标记，不强制中断业务线程。
     */
    func cancel(): Unit {
        cancelled.store(true)
    }
    /**
     * 单独判断执行截止时间是否已到，与主动停止标记区分。
     * @return 达到执行截止时间时返回 true，主动停止本身不改变该条件。
     */
    func timedOut(): Bool {
        return DateTime.now() >= deadline
    }
}

/** 业务处理函数：接收独享上下文并返回结果，允许被调度器并发调用。 */
public type JobHandler = (JobContext) -> ExecuteResult
