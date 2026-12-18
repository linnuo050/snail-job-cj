package snailjob

import std.env.getStdErr
import std.sync.Mutex
import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonString}
import stdx.log.{Attr, Logger, LogLevel, LogRecord}

/**
 * 日志严重程度，Off 表示关闭相应输出通道。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public enum ClientLogLevel {
    Trace | Debug | Info | Warn | Error | Off

    /**
     * 按不区分大小写的名称解析日志级别，未知名称直接拒绝。
     * @param text 待解析的日志级别名称。
     * @throws IllegalArgumentException 输入不属于支持的日志级别名称。
     */
    public static func parse(text: String): ClientLogLevel {
        return match (text.toAsciiLower()) {
            case "trace" => Trace
            case "debug" => Debug
            case "info" => Info
            case "warn" => Warn
            case "error" => Error
            case "off" => Off
            case _ => throw IllegalArgumentException("Log level must be TRACE, DEBUG, INFO, WARN, ERROR or OFF")
        }
    }
    /**
     * 返回协议约定的大写日志级别名称。
     */
    public func name(): String {
        return match (this) {
            case Trace => "TRACE"
            case Debug => "DEBUG"
            case Info => "INFO"
            case Warn => "WARN"
            case Error => "ERROR"
            case Off => "OFF"
        }
    }
    /**
     * 返回日志严重程度顺序，用于最低级别过滤。
     */
    func rank(): Int64 {
        return match (this) {
            case Trace => 0
            case Debug => 1
            case Info => 2
            case Warn => 3
            case Error => 4
            case Off => 5
        }
    }
}

/**
 * 默认本地日志输出格式。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public enum ClientLogFormat {
    Text | Json

    /**
     * 按不区分大小写的名称解析日志输出格式，未知名称直接拒绝。
     * @param text 待解析的日志输出格式名称。
     * @throws IllegalArgumentException 输入不属于支持的日志输出格式名称。
     */
    public static func parse(text: String): ClientLogFormat {
        return match (text.toAsciiLower()) {
            case "text" => Text
            case "json" => Json
            case _ => throw IllegalArgumentException("Log format must be TEXT or JSON")
        }
    }
}

/**
 * 已脱敏的结构化日志记录，可交给业务日志系统的适配回调输出。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ClientLogRecord {
    // timestamp：记录生成的 Unix 毫秒时间戳。
    public let timestamp: Int64
    // level：日志严重程度。
    public let level: ClientLogLevel
    // logger：日志所属组件或业务执行器名称。
    public let logger: String
    // message：已经脱敏并按字节上限截断的日志消息。
    public let message: String
    // location：业务显式传入的逻辑位置，不自动读取调用栈。
    public let location: String
    // detail：日志异常详情或补充说明。
    public let detail: String
    // jobId：服务端任务标识，使用 64 位整数保持精度。
    public let jobId: Int64
    // taskBatchId：本次调度的批次标识。
    public let taskBatchId: Int64
    // taskId：批次内的任务执行标识。
    public let taskId: Int64

    /**
     * 记录生成时间，保存已脱敏的日志字段和任务身份。
     * @param level 日志严重程度。
     * @param logger 本条日志所属组件或业务执行器的名称字符串。
     * @param message 已经脱敏并按字节上限截断的日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     * @param detail 日志异常详情或补充说明。
     * @param jobId 服务端任务标识，使用 64 位整数保持精度。
     * @param taskBatchId 本次调度的批次标识。
     * @param taskId 批次内的任务执行标识。
     */
    init(level: ClientLogLevel, logger: String, message: String, location: String, detail: String, jobId: Int64,
        taskBatchId: Int64, taskId: Int64) {
        timestamp = DateTime.now().toUnixTimeStamp().toMilliseconds()
        this.level = level
        this.logger = logger
        this.message = message
        this.location = location
        this.detail = detail
        this.jobId = jobId
        this.taskBatchId = taskBatchId
        this.taskId = taskId
    }

    /**
     * 将已脱敏的日志字段和任务身份编码为 JSON 文本。
     */
    public func toJsonString(): String {
        return jsonObject(
            [("timestamp", JsonInt(timestamp)), ("level", JsonString(level.name())), ("logger", JsonString(logger)),
                ("message", JsonString(message)), ("location", JsonString(location)), ("detail", JsonString(detail)),
                ("jobId", JsonInt(jobId)), ("taskBatchId", JsonInt(taskBatchId)), ("taskId", JsonInt(taskId))])
            .toString()
    }
}

// CONSOLE_LOG_MUTEX：串行写入标准错误流，防止多客户端日志交错。
private let CONSOLE_LOG_MUTEX = Mutex()

/**
 * 统一进行日志级别过滤、敏感值脱敏、文本截断及本地输出。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ClientLogger {
    // config：客户端配置，构造客户端时复制为独立快照。
    private let config: ClientConfig
    /**
     * 保存用于过滤、脱敏及输出的配置快照。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     */
    init(config: ClientConfig) {
        this.config = config
    }

    /**
     * 先替换 Token 及显式敏感值，再在完整 UTF-8 字符边界截断字段。
     * @param value 需要执行字面脱敏及 UTF-8 截断的原始文本。
     */
    func sanitize(value: String): String {
        // clean：完成字面脱敏、待按 UTF-8 边界截断的文本。
        var clean = value.replace(config.token, "[redacted]")
        // secret：本轮需从日志文本中替换掉的敏感值。
        for (secret in config.logRedactedValues) {
            clean = clean.replace(secret, "[redacted]")
        }
        // suffix：日志被截断时追加的固定提示。
        let suffix = " [truncated]"
        if (clean.size > config.maxLogMessageBytes) {
            // end：完整 UTF-8 字符边界处的截断位置。
            var end = config.maxLogMessageBytes - suffix.size
            while (end > 0 && (clean[end] & UTF8_CONTINUATION_MASK) == UTF8_CONTINUATION_TAG) {
                end--
            }
            clean = clean[..end] + suffix
        }
        return clean
    }

    /**
     * 创建已脱敏且附带任务身份的日志记录，按配置保留显式位置。
     * @param level 日志严重程度。
     * @param scope 本条日志所属组件或业务执行器名称。
     * @param message 需要过滤、脱敏和输出的日志消息。
     * @param location 业务显式传入的逻辑位置，不自动读取调用栈。
     * @param detail 日志异常详情或补充说明。
     * @param task 可选的原始调度请求，用于附加任务身份；None 表示客户端级日志。
     */
    func record(level: ClientLogLevel, scope: String, message: String, location!: String = "", detail!: String = "",
        task!: ?DispatchRequest = None): ClientLogRecord {
        return ClientLogRecord(level, sanitize(scope), sanitize(message), if (config.logIncludeLocation) {
            sanitize(location)
        } else {
            ""
        }, sanitize(detail), task?.jobId ?? 0, task?.taskBatchId ?? 0, task?.taskId ?? 0)
    }

    /**
     * 检查本地日志开关、最低级别和 Off 状态。
     * @param level 日志严重程度。
     */
    func localEnabled(level: ClientLogLevel): Bool {
        return config.localLogEnabled && level.rank() >= config.localLogLevel.rank() && level.rank() <
            ClientLogLevel.Off.rank()
    }
    /**
     * 检查远程日志开关、最低级别和 Off 状态。
     * @param level 日志严重程度。
     */
    func remoteEnabled(level: ClientLogLevel): Bool {
        return config.remoteLogEnabled && level.rank() >= config.remoteLogLevel.rank() && level.rank() <
            ClientLogLevel.Off.rank()
    }

    /**
     * 调用业务日志回调或串行写标准错误流，输出异常不影响任务结果。
     * @param record 当前结构化日志记录。
     */
    func write(record: ClientLogRecord): Unit {
        if (!localEnabled(record.level)) {
            return
        }
        // sink：当前启用的业务回调或日志适配器。
        if (let Some(sink) <- config.localLogSink) {
            try {
                sink(record)
            } catch (_: Exception) {
                // 不回显日志回调异常，避免泄露凭据或业务数据。
                try {
                    // fallback：回调失败时的固定诊断，避免泄露异常内容。
                    let fallback = match (config.logFormat) {
                        case Json => "{\"level\":\"ERROR\",\"logger\":\"snailjob\",\"message\":\"Local log sink failed\"}\n"
                        case Text => "SnailJob local log sink failed\n"
                    }
                    synchronized(CONSOLE_LOG_MUTEX) {
                        // output：本进程标准错误流。
                        let output = getStdErr()
                        output.write(fallback.toArray())
                        output.flush()
                    }
                } catch (_: Exception) {
                    ()
                } // 两种本地输出均失败也不改变任务执行结果。
            }
            return
        }
        // line：按选定格式编码、待写入标准错误流的日志行。
        let line = match (config.logFormat) {
            case Json => record.toJsonString()
            case Text => "${record.timestamp} ${record.level.name()} [${record.logger}] jobId=${record.jobId} batchId=${record.taskBatchId} taskId=${record.taskId} ${JsonString(record.message).toJsonString()} location=${JsonString(record.location).toJsonString()} detail=${JsonString(record.detail).toJsonString()}"
        }
        try {
            synchronized(CONSOLE_LOG_MUTEX) {
                // output：本进程标准错误流。
                let output = getStdErr()
                output.write((line + "\n").toArray())
                output.flush()
            }
        } catch (_: Exception) {
            ()
        } // 本地日志输出异常不影响任务执行结果。
    }

    /**
     * 按组件、级别和详情构造已脱敏记录，再进入本地输出流程。
     * @param level 日志严重程度。
     * @param message 需要过滤、脱敏和输出的日志消息。
     * @param scope 本条日志所属组件或业务执行器名称。
     * @param detail 日志异常详情或补充说明。
     */
    func log(level: ClientLogLevel, message: String, scope!: String = "snailjob", detail!: String = ""): Unit {
        write(record(level, scope, message, detail: detail))
    }
}

/**
 * 传输日志桥接器，禁用底层调试输出，避免 HPACK 和帧转储暴露认证字节。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TransportLogBridge <: Logger {
    // sink：当前启用的业务回调或日志适配器。
    let sink: ClientLogger
    /**
     * 绑定 SDK 日志器，供传输组件转发安全级别的日志。
     * @param sink 当前启用的业务回调或日志适配器。
     */
    init(sink: ClientLogger) {
        this.sink = sink
    }
    /** 固定使用 WARN 级别并忽略外部修改，避免底层调试输出暴露凭据。 */
    public mut prop level: LogLevel {
        get() {
            LogLevel.WARN
        }
        set(_) {
            ()
        }
    }
    /**
     * 保持同一个日志桥接实例，不接收额外底层调试属性。
     */
    public func withAttrs(_: Array<Attr>): Logger {
        return this
    }
    /**
     * 返回桥接状态，日志桥接不持有独立关闭资源。
     */
    public func isClosed(): Bool {
        return false
    }
    /**
     * 桥接器无独立资源，关闭时无需执行额外操作。
     */
    public func close(): Unit {}
    /**
     * 仅转发底层 WARN 及以上日志，并经过 SDK 日志器脱敏后本地输出。
     * @param record 底层传输组件提供的原始日志，只转发 WARN 及以上级别。
     */
    public func log(record: LogRecord): Unit {
        if (record.level >= LogLevel.WARN) {
            sink.log(if (record.level >= LogLevel.ERROR) {
                ClientLogLevel.Error
            } else {
                ClientLogLevel.Warn
            }, record.message, scope: "snailjob.transport")
        }
    }
}
