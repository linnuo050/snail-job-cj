package snailjob

import std.io.ByteBuffer
import std.sync.AtomicInt64
import stdx.encoding.json.{JsonString, JsonValue}

// checks：已经通过的测试断言总数。
var checks: Int64 = 0

/**
 * 执行断言并累计通过数，失败时抛出说明测试场景的异常。
 * @param ok 当前断言条件是否成立。
 * @param description 断言失败时说明测试场景的文本。
 */
func check(ok: Bool, description: String): Unit {
    if (!ok) {
        throw IllegalStateException("FAILED: ${description}")
    }
    checks++
}

/**
 * 执行预期被拒绝的操作，捕获异常后返回是否符合预期。
 * @param action 本用例需要执行或验证拒绝行为的操作。
 */
func rejects(action: () -> Unit): Bool {
    try {
        action()
        return false
    } catch (_: Exception) {
        return true
    }
}

/**
 * 运行全部原生测试，失败时返回非零退出码。
 */
main(): Int64 {
    try {
        // 已知正确的 protobuf 字节：请求标识 150、状态 1、说明 ok、数据 true。
        // response：当前调用对应的 RPC 响应。
        let response = decodeResponse([8, 150, 1, 16, 1, 26, 2, 111, 107, 34, 4, 116, 114, 117, 101])
        check(response.reqId == 150 && response.status == 1 && response.data == "true", "protobuf golden response")
        // unknown：包含未知 protobuf 字段的兼容性测试数据。
        let unknown = decodeResponse([8, 1, 16, 1, 82, 3, 97, 98, 99])
        check(unknown.status == 1, "skip unknown protobuf fields")
        check(
            rejects(
                {
                    =>
                        decodeResponse([26, 5, 1])
                        ()
                }
            ),
            "reject truncated length field"
        )
        check(
            rejects(
                {
                    =>
                        decodeResponse([8, 128])
                        ()
                }
            ),
            "reject truncated varint"
        )
        check(
            rejects(
                {
                    =>
                        decodeResponse([8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 2])
                        ()
                }
            ),
            "reject varint overflow"
        )
        // request：当前处理的调度或 RPC 请求。
        let request = RpcRequest()
        request.reqId = 9007199254740993
        request.uri = "/job/dispatch/v1"
        request.body = "[{\"argsStr\":\"中文\"}]"
        request.headers["SJ-TOKEN"] = "test-token"
        // parsed：协议编码后重新解码得到的结果。
        let parsed = decodeRequest(encodeRequest(request))
        check(parsed.reqId == 9007199254740993 && parsed.body == request.body && parsed.headers["SJ-TOKEN"] ==
            "test-token", "64-bit IDs, unicode and metadata")
        // frame：包含压缩标志、网络字节序长度及消息体的 gRPC 帧。
        let frame = grpcFrame(encodeRequest(request))
        // input：本用例输入的 JSON 对象。
        let input = ByteBuffer()
        input.write(frame)
        check(decodeRequest(readRpcBody(input)).uri == request.uri, "gRPC frame round trip")
        // badFrame：故意破坏长度字段的 gRPC 测试帧。
        let badFrame = ByteBuffer()
        badFrame.write([0, 0, 0, 0, 5, 1])
        check(
            rejects(
                {
                    =>
                        readRpcBody(badFrame)
                        ()
                }
            ),
            "reject mismatched frame length"
        )
        // compressed：设置了压缩标志、应被拒绝的 gRPC 测试帧。
        let compressed = ByteBuffer()
        compressed.write([1, 0, 0, 0, 0])
        check(
            rejects(
                {
                    =>
                        readRpcBody(compressed)
                        ()
                }
            ),
            "reject unadvertised compression"
        )
        check(
            rejects(
                {
                    =>
                        grpcFrame(Array<UInt8>(MAX_RPC_BYTES + 1, repeat: 0))
                        ()
                }
            ),
            "bound message size"
        )
        // raw：保留完整协议字段的原始 JSON 请求。
        let raw = objectValue(
            JsonValue.fromStr(
                "{\"jobId\":\"9007199254740993\",\"taskBatchId\":2,\"taskId\":3,\"taskType\":1,\"executorInfo\":\"hello\",\"executorTimeout\":10,\"argsStr\":\"{\\\"jobParams\\\":{\\\"name\\\":\\\"中文\\\"}}\"}"))
        // context：本次执行独享的参数、日志和取消上下文。
        let context = JobContext(DispatchRequest(raw), {_, _, _, _ => ()})
        check(context.jobId == 9007199254740993 && objectValue(context.jobParams)["name"].toJsonString() == "\"中文\"",
            "Java jobParams envelope and string IDs")
        context.cancel()
        check(context.isCancelled() && rejects({=> context.checkCancellation()}), "cooperative cancellation")
        // config：客户端配置，构造客户端时复制为独立快照。
        let config = ClientConfig()
        config.maxConcurrentTasks = 0
        check(rejects({=> config.validate()}), "reject invalid capacity")
        // client：SDK 客户端实例或复用的 HTTP/2 客户端。
        let client = SnailJobClient(ClientConfig())
        client.register("hello", {_ => ExecuteResult.success()})
        check(rejects({=> client.register("hello", {_ => ExecuteResult.success()})}), "reject duplicate executors")
        // snapshot：当前采样得到的状态快照。
        let snapshot = config.snapshot()
        config.groupName = "changed"
        check(snapshot.groupName != config.groupName, "defensive configuration snapshot")
        // left：JSON 语义比较的左侧输入。
        let left = JsonValue.fromStr("{\"a\":1,\"b\":{\"x\":2,\"y\":3}}")
        // right：JSON 语义比较的右侧输入。
        let right = JsonValue.fromStr("{\"b\":{\"y\":3,\"x\":2},\"a\":1}")
        check(sameJson(left, right), "JSON object order does not change dispatch identity")
        check(!sameJson(left, JsonValue.fromStr("{\"a\":2}")), "conflicting dispatch content remains distinct")
        println("Checking configurationAndLoggingChecks")
        configurationAndLoggingChecks()
        println("Checking startupRetryChecks")
        startupRetryChecks()
        println("Checking startupConnectionChecks")
        startupConnectionChecks()
        println("Checking schedulerChecks")
        schedulerChecks()
        println("Checking runtimeBehaviorChecks")
        runtimeBehaviorChecks()
        println("Checking resultStoreChecks")
        resultStoreChecks()
        println("Checking lifecycleChecks")
        lifecycleChecks()
        println("Checking persistenceRuntimeChecks")
        persistenceRuntimeChecks()
        println("Checking runtimeStressChecks")
        runtimeStressChecks()
        println("Passed ${checks} native SDK checks")
        return 0
    } catch (e: Exception) {
        // e：当前捕获的异常，记录前须经过脱敏。
        eprintln(e.message)
        return 1
    }
}

/**
 * 验证配置快照、标签、日志格式、脱敏截断和自定义输出。
 */
func configurationAndLoggingChecks(): Unit {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = ClientConfig()
    config.labels["env"] = "production"
    config.labels["app"] = "示例应用"
    config.validate()
    // labels：用于服务端路由筛选的自定义标签。
    let labels = objectValue(JsonValue.fromStr(config.effectiveLabels()))
    check(textField(labels, "state") == "up" && textField(labels, "source") == "cj" && textField(labels, "app") ==
        "示例应用", "custom labels retain required routing labels")
    // copy：复制配置或模型得到的独立副本。
    let copy = config.snapshot()
    config.labels["env"] = "changed"
    check(copy.labels["env"] == "production", "label map snapshot is isolated")
    config.labels["state"] = "down"
    check(rejects({=> config.validate()}), "reject conflicting reserved labels")
    config.labels.remove("state")
    config.labels["bad key"] = "test"
    check(rejects({=> config.validate()}), "reject illegal label keys")
    config.labels.remove("bad key")
    config.labels["line"] = "one\ntwo"
    check(rejects({=> config.validate()}), "reject control characters in labels")
    config.labels.remove("line")
    config.labels["large"] = String.fromUtf8(Array<UInt8>(512, repeat: 97))
    check(rejects({=> config.validate()}), "reject encoded labels beyond database budget")
    check(ClientLogLevel.parse("debug").rank() == 1 && ClientLogLevel.parse("OFF").rank() == 5,
        "case-insensitive log levels")
    check(
        rejects(
            {
                =>
                    ClientLogLevel.parse("typo")
                    ()
            }
        ),
        "reject unknown log level"
    )
    check(
        rejects(
            {
                =>
                    ClientLogFormat.parse("xml")
                    ()
            }
        ),
        "reject unknown log format"
    )
    // logging：日志级别、格式和脱敏用例的配置。
    let logging = ClientConfig()
    logging.token = "actual-token"
    logging.logRedactedValues = ["business-secret"]
    logging.localLogLevel = ClientLogLevel.Warn
    logging.remoteLogLevel = ClientLogLevel.Debug
    logging.logIncludeLocation = true
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger = ClientLogger(logging)
    check(!logger.localEnabled(ClientLogLevel.Info) && logger.localEnabled(ClientLogLevel.Error),
        "local threshold is independent")
    check(logger.remoteEnabled(ClientLogLevel.Debug) && !logger.remoteEnabled(ClientLogLevel.Trace),
        "remote threshold is independent")
    // record：当前结构化日志记录。
    let record = logger.record(ClientLogLevel.Error, "scope-actual-token", "actual-token business-secret\n中文",
        location: "file:business-secret", detail: "actual-token")
    // encoded：用于长度校验或构造副本的序列化 JSON。
    let encoded = record.toJsonString()
    check(!encoded.contains("actual-token") && !encoded.contains("business-secret") && encoded.contains("[redacted]"),
        "redact message, scope, location and exception detail")
    check(!encoded.contains("\n") && textField(objectValue(JsonValue.fromStr(encoded)), "message").contains("中文"),
        "JSON log record is one line and preserves unicode")
    logging.maxLogMessageBytes = 128
    // oversized：超过允许长度的协议测试数据。
    let oversized = "actual-token" + String.fromUtf8(Array<UInt8>(100, repeat: 97)) +
        "中文中文中文中文中文中文中文中文中文中文"
    // bounded：验证日志字段字节上限的测试配置。
    let bounded = logger.sanitize(oversized)
    check(bounded.size <= 128 && bounded.endsWith("[truncated]") && !bounded.contains("actual-token"),
        "redact before UTF-8 safe bounded truncation")
    logging.logIncludeLocation = false
    check(logger.record(ClientLogLevel.Info, "test", "test", location: "hidden").location.isEmpty(),
        "location can be disabled")
    logging.localLogLevel = ClientLogLevel.Off
    check(!logger.localEnabled(ClientLogLevel.Error), "OFF disables local output")
    logging.localLogEnabled = false
    logging.remoteLogEnabled = false
    check(!logger.localEnabled(ClientLogLevel.Error) && !logger.remoteEnabled(ClientLogLevel.Error),
        "independent sink switches disable output")
    // delivered：测试日志回调实际收到的文本。
    let delivered = AtomicInt64(0)
    // adapterConfig：启用自定义本地日志回调的测试配置。
    let adapterConfig = ClientConfig()
    adapterConfig.token = "adapter-token"
    adapterConfig.localLogSink = Some(
        {
            // item：元数据映射条目的内部字段标记。
            item =>
                check(!item.message.contains("adapter-token"), "custom sink only receives sanitized records")
                delivered.fetchAdd(1)
        }
    )
    // adapter：验证自定义日志输出回调的日志适配器。
    let adapter = ClientLogger(adapterConfig)
    adapter.log(ClientLogLevel.Info, "adapter-token")
    check(delivered.load() == 1, "custom local logging adapter")
    adapterConfig.localLogSink = Some({_ => throw IllegalStateException("sensitive sink failure")})
    check(!rejects({=> adapter.log(ClientLogLevel.Info, "test")}), "sink failure does not fail application work")
    // closedTransport：已经关闭、用于检查后续请求被拒绝的传输对象。
    let closedTransport = RpcTransport(ClientConfig(), "test-client")
    closedTransport.close()
    check(
        rejects(
            {
                =>
                    closedTransport.call("/beat", JsonString("PING"))
                    ()
            }
        ),
        "closed transport rejects new calls"
    )
}
