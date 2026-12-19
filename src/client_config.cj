package snailjob

import std.collection.HashMap
import stdx.encoding.json.{JsonObject, JsonString, JsonValue}

/**
 * 客户端配置，构造客户端时校验并复制，原配置的后续修改不影响已构造实例。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ClientConfig {
    // serverHost：服务端 gRPC 主机名或 IP，不包含协议前缀。
    public var serverHost: String = "127.0.0.1"
    // serverPort：服务端明文 gRPC 端口。
    public var serverPort: UInt16 = 17888
    // bindHost：本机回调监听地址。
    public var bindHost: String = "127.0.0.1"
    // advertiseHost：注册给服务端的回调地址，须能从服务端访问。
    public var advertiseHost: String = "127.0.0.1"
    // port：客户端回调监听端口。
    public var port: UInt16 = 17889
    // namespaceId：服务端命名空间唯一标识。
    public var namespaceId: String = "764d604ec6fc45f68cd92514c40e9e1a"
    // groupName：服务端任务分组名称。
    public var groupName: String = "snail_job_demo_group"
    // token：分组认证凭据，不得记录或提交实际业务凭据。
    public var token: String = "SJ_Wyz3dmsdbDOkDujOTSSoBjGQP1BMsVnj"
    // heartbeatSeconds：心跳间隔，单位秒，允许 1..15。
    public var heartbeatSeconds: Int64 = 10
    // rpcTimeoutSeconds：单次 RPC 和握手超时，单位秒。
    public var rpcTimeoutSeconds: Int64 = 5
    // startupMaxAttempts：启动尝试总次数，包含首次，1 表示不重试。
    public var startupMaxAttempts: Int64 = 3
    // startupRetryIntervalSeconds：启动通信失败后的固定重试间隔，单位秒。
    public var startupRetryIntervalSeconds: Int64 = 2
    // maxConcurrentTasks：实例内同时执行的业务函数上限。
    public var maxConcurrentTasks: Int64 = 8
    // maxConcurrentPerJob：同一任务标识的业务并发上限。
    public var maxConcurrentPerJob: Int64 = 4
    // maxConcurrentPerBatch：同一批次的本地并发上限，还受服务端 parallelNum 限制。
    public var maxConcurrentPerBatch: Int64 = 4
    // maxQueuedTasks：全局等待容量，0 表示只接受可立即执行的任务。
    public var maxQueuedTasks: Int64 = 1024
    // maxQueuedTasksPerJob：同一任务标识的等待队列容量。
    public var maxQueuedTasksPerJob: Int64 = 128
    // maxRetainedTasks：运行、排队、待补报及未过期终态记录的总容量。
    public var maxRetainedTasks: Int64 = 4096
    // resultRetentionSeconds：从终态开始计算的保留秒数，清理还要求已确认且函数已退出。
    public var resultRetentionSeconds: Int64 = 3600
    // shutdownGraceSeconds：关闭时等待执行及结果排空的宽限秒数。
    public var shutdownGraceSeconds: Int64 = 10
    // resultStoreDirectory：结果存储的专用本地目录；空字符串保持内存模式。
    public var resultStoreDirectory: String = ""
    // maxResultStoreBytes：已存储结果和在途结果预留空间的总字节预算。
    public var maxResultStoreBytes: Int64 = 256 * 1024 * 1024
    // maxBufferedLogs：远程日志队列的条数上限。
    public var maxBufferedLogs: Int64 = 1024
    // maxBufferedLogBytes：远程日志队列编码后的字节预算。
    public var maxBufferedLogBytes: Int64 = 8 * 1024 * 1024
    // labels：用于服务端路由筛选的自定义标签。
    public var labels: HashMap<String, String> = HashMap<String, String>()
    // localLogEnabled：是否启用本地日志输出。
    public var localLogEnabled: Bool = true
    // remoteLogEnabled：是否向服务端上传任务日志。
    public var remoteLogEnabled: Bool = true
    // localLogLevel：本地输出的最低日志级别。
    public var localLogLevel: ClientLogLevel = ClientLogLevel.Info
    // remoteLogLevel：远程上传的最低日志级别。
    public var remoteLogLevel: ClientLogLevel = ClientLogLevel.Info
    // logFormat：默认本地输出格式，支持文本或 JSON。
    public var logFormat: ClientLogFormat = ClientLogFormat.Text
    // logIncludeLocation：是否保留业务显式传入的日志位置。
    public var logIncludeLocation: Bool = false
    // logRedactedValues：除 Token 外按字面匹配脱敏的敏感值集合。
    public var logRedactedValues: Array<String> = Array<String>()
    // maxLogMessageBytes：单个日志文本字段的最大 UTF-8 字节数。
    public var maxLogMessageBytes: Int64 = 16384
    // localLogSink：已脱敏日志的业务输出回调，须线程安全且快速返回。
    public var localLogSink: ?(ClientLogRecord) -> Unit = None

    // monitoringIntervalSeconds：监控快照回调间隔，单位秒。
    public var monitoringIntervalSeconds: Int64 = 1
    // alertIntervalSeconds：同一告警码的最小投递间隔，单位秒。
    public var alertIntervalSeconds: Int64 = 30
    // resultBacklogAlertThreshold：待确认结果达到该数量时触发积压告警。
    public var resultBacklogAlertThreshold: Int64 = 32
    // resultBacklogAlertSeconds：最老待确认结果达到该秒数时触发积压告警。
    public var resultBacklogAlertSeconds: Int64 = 30
    // metricsSink：可选监控快照回调，在监控线程调用，不得重入客户端启停。
    public var metricsSink: ?(ClientMetrics) -> Unit = None
    // alertSink：可选告警回调，在监控线程调用，不得重入客户端启停。
    public var alertSink: ?(ClientAlert) -> Unit = None

    /**
     * 复制配置及可变集合，形成独立快照。
     */
    func snapshot(): ClientConfig {
        // copy：复制配置及集合后得到的独立配置快照。
        let copy = ClientConfig()
        copy.serverHost = serverHost
        copy.serverPort = serverPort
        copy.bindHost = bindHost
        copy.advertiseHost = advertiseHost
        copy.port = port
        copy.namespaceId = namespaceId
        copy.groupName = groupName
        copy.token = token
        copy.heartbeatSeconds = heartbeatSeconds
        copy.rpcTimeoutSeconds = rpcTimeoutSeconds
        copy.startupMaxAttempts = startupMaxAttempts
        copy.startupRetryIntervalSeconds = startupRetryIntervalSeconds
        copy.maxConcurrentTasks = maxConcurrentTasks
        copy.maxRetainedTasks = maxRetainedTasks
        copy.resultRetentionSeconds = resultRetentionSeconds
        copy.shutdownGraceSeconds = shutdownGraceSeconds
        copy.resultStoreDirectory = resultStoreDirectory
        copy.maxResultStoreBytes = maxResultStoreBytes
        copy.maxBufferedLogs = maxBufferedLogs
        copy.maxBufferedLogBytes = maxBufferedLogBytes
        copy.labels = labels.clone()
        copy.localLogEnabled = localLogEnabled
        copy.remoteLogEnabled = remoteLogEnabled
        copy.localLogLevel = localLogLevel
        copy.remoteLogLevel = remoteLogLevel
        copy.logFormat = logFormat
        copy.logIncludeLocation = logIncludeLocation
        copy.logRedactedValues = logRedactedValues.clone()
        copy.maxLogMessageBytes = maxLogMessageBytes
        copy.localLogSink = localLogSink
        copy.maxConcurrentPerJob = maxConcurrentPerJob
        copy.maxConcurrentPerBatch = maxConcurrentPerBatch
        copy.maxQueuedTasks = maxQueuedTasks
        copy.maxQueuedTasksPerJob = maxQueuedTasksPerJob
        copy.monitoringIntervalSeconds = monitoringIntervalSeconds
        copy.alertIntervalSeconds = alertIntervalSeconds
        copy.resultBacklogAlertThreshold = resultBacklogAlertThreshold
        copy.resultBacklogAlertSeconds = resultBacklogAlertSeconds
        copy.metricsSink = metricsSink
        copy.alertSink = alertSink
        return copy
    }

    /**
     * 合并自定义与保留标签，生成服务端标签路由使用的 JSON。
     */
    func effectiveLabels(): String {
        // values：合并自定义标签与固定保留标签的 JSON 字段映射。
        let values = HashMap<String, JsonValue>()
        // key：自定义标签的键，须满足长度和 ASCII 字符约束。
        // value：待合并或校验的自定义标签值。
        for ((key, value) in labels) {
            values[key] = JsonString(value)
        }
        values["state"] = JsonString("up")
        values["source"] = JsonString("cj")
        return JsonObject(values).toString()
    }

    /**
     * 校验地址、间隔、容量、标签及日志参数，非法配置直接抛出异常。
     * @throws IllegalArgumentException 必填字段、数值范围、标签或敏感值配置非法。
     */
    public func validate(): Unit {
        validateRequiredFields()
        validateLimits()
        validateLabels()
        validateRedactions()
        validateResultStore()
    }

    /**
     * 校验连接地址与认证身份的必填字段。
     * @throws IllegalArgumentException 任一地址、命名空间、分组或 Token 为空。
     */
    private func validateRequiredFields(): Unit {
        if (serverHost.isEmpty() || bindHost.isEmpty() || advertiseHost.isEmpty() || namespaceId.isEmpty() ||
            groupName.isEmpty() || token.isEmpty()) {
            throw IllegalArgumentException("Host, namespace, group and token must not be empty")
        }
    }

    /**
     * 校验通信、调度、日志预算和监控参数的数值范围。
     * @throws IllegalArgumentException 端口为零，或间隔、并发、容量及日志预算超出允许范围。
     */
    private func validateLimits(): Unit {
        if (serverPort == 0 || port == 0 || heartbeatSeconds < 1 || heartbeatSeconds > MAX_HEARTBEAT_SECONDS ||
            rpcTimeoutSeconds < 1 || startupMaxAttempts < 1 || startupMaxAttempts > MAX_STARTUP_ATTEMPTS ||
            startupRetryIntervalSeconds < 1 || startupRetryIntervalSeconds > MAX_STARTUP_RETRY_SECONDS ||
            maxConcurrentTasks < 1 || maxRetainedTasks < maxConcurrentTasks || maxBufferedLogs < 1 ||
            resultRetentionSeconds < 1 || shutdownGraceSeconds < 0 || maxLogMessageBytes < MIN_LOG_MESSAGE_BYTES ||
            maxLogMessageBytes > MAX_LOG_MESSAGE_BYTES || maxBufferedLogBytes < MIN_LOG_BUFFER_BYTES ||
            maxBufferedLogBytes > MAX_LOG_BUFFER_BYTES) {
            throw IllegalArgumentException("Invalid port, interval, concurrency or buffer configuration")
        }
        if (maxConcurrentPerJob < 1 || maxConcurrentPerBatch < 1 || maxQueuedTasks < 0 || maxQueuedTasksPerJob < 0 ||
            monitoringIntervalSeconds < 1 || monitoringIntervalSeconds > MAX_MONITORING_INTERVAL_SECONDS ||
            alertIntervalSeconds < 1 || resultBacklogAlertThreshold < 1 || resultBacklogAlertSeconds < 1) {
            throw IllegalArgumentException("Invalid scheduling or monitoring configuration")
        }
    }

    /**
     * 校验标签数量、字符、保留值及编码后的大小。
     * @throws IllegalArgumentException 标签数量、键值字符、保留值或编码后的大小不满足限制。
     */
    private func validateLabels(): Unit {
        if (labels.size > MAX_CUSTOM_LABELS) {
            throw IllegalArgumentException("At most 30 custom labels are allowed")
        }
        // key：自定义标签的键，须满足长度和 ASCII 字符约束。
        // value：待合并或校验的自定义标签值。
        for ((key, value) in labels) {
            if (key.isEmpty() || key.size > MAX_LABEL_KEY_BYTES) {
                throw IllegalArgumentException("Invalid label key length")
            }
            // byte：本轮待校验标签字符的 UTF-8 编码字节。
            for (byte in key.toArray()) {
                if (!((byte >= ASCII_UPPER_START && byte <= ASCII_UPPER_END) || (byte >= ASCII_LOWER_START && byte <=
                    ASCII_LOWER_END) || (byte >= ASCII_DIGIT_START && byte <= ASCII_DIGIT_END) || byte ==
                    ASCII_UNDERSCORE || byte == ASCII_HYPHEN || byte == ASCII_DOT)) {
                    throw IllegalArgumentException("Label keys allow only letters, digits, underscore, dot and hyphen")
                }
            }
            // byte：本轮待校验标签字符的 UTF-8 编码字节。
            for (byte in value.toArray()) {
                if (byte < ASCII_SPACE || byte == ASCII_DELETE) {
                    throw IllegalArgumentException("Control characters in label value")
                }
            }
            if ((key == "state" && value != "up") || (key == "source" && value != "cj")) {
                throw IllegalArgumentException("Labels state=up and source=cj are reserved")
            }
        }
        if (effectiveLabels().size > MAX_LABEL_JSON_BYTES) {
            throw IllegalArgumentException("Encoded labels exceed the server's 512-byte budget")
        }
    }

    /**
     * 校验显式敏感值的条数及单项字节数。
     * @throws IllegalArgumentException 额外敏感值数量过多，或单项为空或超过字节上限。
     */
    private func validateRedactions(): Unit {
        if (logRedactedValues.size > MAX_LOG_REDACTION_VALUES) {
            throw IllegalArgumentException("At most 32 log redaction values are allowed")
        }
        // value：待校验的额外敏感值，按 UTF-8 字节数限制长度。
        for (value in logRedactedValues) {
            if (value.isEmpty() || value.size > MAX_REDACTION_VALUE_BYTES) {
                throw IllegalArgumentException("Invalid log redaction value length")
            }
        }
    }

    /**
     * 校验可选结果存储的预算和恢复记录上限。
     * @throws IllegalArgumentException 存储预算、记录数或目录字符串不合法。
     */
    private func validateResultStore(): Unit {
        if (maxResultStoreBytes < MAX_STORE_RECORD_BYTES || maxResultStoreBytes > MAX_RESULT_STORE_BYTES || (!resultStoreDirectory
            .isEmpty() && maxRetainedTasks > MAX_PERSISTED_TASKS)) {
            throw IllegalArgumentException("Invalid result store capacity")
        }
        // byte：目录文本中不允许出现的空字符和控制字符。
        for (byte in resultStoreDirectory.toArray()) {
            if (byte < ASCII_SPACE || byte == ASCII_DELETE) {
                throw IllegalArgumentException("Control characters in result store directory")
            }
        }
    }
}
