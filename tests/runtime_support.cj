package snailjob

import snailjob_h2c.{FuncHandler, HttpContext, Server, ServerBuilder}
import std.collection.HashMap
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.DateTime
import stdx.encoding.json.{JsonArray, JsonBool, JsonInt, JsonObject, JsonString, JsonValue}

/**
 * 使用真实 h2c 传输的本地模拟服务端，已确认结果在模拟重启之间保留。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RuntimeTestServer {
    // port：本地模拟服务端监听端口，0 表示首次由系统分配。
    var port: UInt16 = 0
    // rejectResults：控制模拟服务端是否返回结果未确认。
    let rejectResults = AtomicBool(false)
    // rejectLogs：控制模拟服务端是否返回日志未确认。
    let rejectLogs = AtomicBool(false)
    // resultAttempts：模拟服务端收到结果上传的累计次数。
    let resultAttempts = AtomicInt64(0)
    // logAttempts：模拟服务端收到日志上传的累计次数。
    let logAttempts = AtomicInt64(0)
    // heartbeats：模拟服务端收到的心跳累计次数。
    let heartbeats = AtomicInt64(0)
    // mutex：保护本对象共享状态的互斥锁。
    private let mutex = Mutex()
    // results：模拟服务端已确认的唯一任务及其终态。
    private let results = HashMap<Int64, Int64>()
    // server：当前本地模拟服务端监听器。
    private var server: ?Server = None
    // worker：当前后台任务的执行句柄。
    private var worker: ?Future<Unit> = None

    /**
     * 启动本地模拟服务并等待绑定就绪，允许同一模拟服务实例用于重启恢复测试。
     */
    func start(): Unit {
        // ready：当前步骤是否就绪或任务是否可立即执行。
        let ready = AtomicBool(false)
        // failed：模拟监听服务启动或运行失败的标记。
        let failed = AtomicBool(false)
        // quiet：关闭本地日志以减少测试输出的配置。
        let quiet = ClientConfig()
        quiet.localLogEnabled = false
        // listener：已经构建的本地 HTTP/2 监听服务。
        let listener = ServerBuilder()
            .addr("127.0.0.1")
            .port(port)
            .logger(TransportLogBridge(ClientLogger(quiet)))
            .afterBind({=> ready.store(true)})
            .build()
        // 回调参数：ctx 为 当前 HTTP 请求回调或业务执行上下文。
        listener.distributor.register(GRPC_METHOD, FuncHandler({ctx => handle(ctx)}))
        server = listener
        worker = spawn {
            try {
                listener.serve()
            } catch (_: Exception) {
                failed.store(true)
            }
        }
        for (_ in 0..200) {
            if (ready.load() || failed.load()) {
                break
            }
            sleep(Duration.millisecond * 10)
        }
        if (!ready.load() || failed.load()) {
            stop()
            throw IllegalStateException("Runtime test server failed to bind")
        }
        port = listener.port
    }
    /**
     * 关闭本地模拟监听器并等待线程结束，保留已确认结果以便重启恢复测试。
     */
    func stop(): Unit {
        // listener：需要关闭的模拟服务端监听器。
        if (let Some(listener) <- server) {
            listener.close()
        }
        worker?.get()
        server = None
        worker = None
    }
    /**
     * 在锁内读取指定任务已确认的终态，尚未确认时返回 0。
     * @param taskId 批次内的任务执行标识。
     */
    func result(taskId: Int64): Int64 {
        synchronized(mutex) {
            return results.get(taskId) ?? 0
        }
    }
    /**
     * 在锁内读取模拟服务端已确认的唯一任务数量。
     */
    func resultCount(): Int64 {
        synchronized(mutex) {
            return results.size
        }
    }

    /**
     * 处理模拟服务端的心跳、结果和日志请求，按开关制造未确认响应。
     * @param ctx 当前 HTTP 请求回调或业务执行上下文。
     */
    private func handle(ctx: HttpContext): Unit {
        // request：当前处理的调度或 RPC 请求。
        let request = decodeRequest(readRpcBody(ctx.request.body))
        // response：当前调用对应的 RPC 响应。
        let response = RpcResponse()
        response.reqId = request.reqId
        response.status = 1
        response.data = "true"
        match (request.uri) {
            case "/beat" => heartbeats.fetchAdd(1)
            case "/report/dispatch/result" =>
                resultAttempts.fetchAdd(1)
                if (rejectResults.load()) {
                    response.data = "false"
                } else {
                    // args：待解析的业务参数文本或 RPC 参数数组。
                    let args = (JsonValue.fromStr(request.body) as JsonArray) ?? throw IllegalArgumentException(
                        "Missing test result")
                    // payload：当前测试或 RPC 请求使用的 JSON 负载。
                    let payload = objectValue(args[0])
                    synchronized(mutex) {
                        results[numberField(payload, "taskId")] = numberField(payload, "taskStatus")
                    }
                }
            case "/batch/server/report/log" =>
                logAttempts.fetchAdd(1)
                if (rejectLogs.load()) {
                    response.data = "false"
                }
            case _ => ()
        }
        ctx
            .responseBuilder
            .status(200)
            .header("content-type", "application/grpc")
            .header("trailer", "grpc-status")
            .body(grpcFrame(encodeResponse(response)))
            .trailer("grpc-status", "0")
    }
}

/**
 * 创建运行时测试配置，缩短心跳和关闭等待时间。
 * @param serverPort 服务端明文 gRPC 端口。
 */
func runtimeConfig(serverPort: UInt16): ClientConfig {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = startupTestConfig(serverPort)
    config.namespaceId = "runtime-test"
    config.groupName = "runtime-test"
    config.token = "runtime-test-token"
    config.heartbeatSeconds = 1
    config.shutdownGraceSeconds = 2
    config.alertIntervalSeconds = 2
    return config
}

/**
 * 通过独立 HTTP/2 通道发送测试请求，并显式附加入站认证元数据。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RuntimeDriver {
    // config：被测 SDK 客户端的配置，驱动使用其回调地址发送调度。
    private let config: ClientConfig
    // lane：当前测试驱动复用的 HTTP/2 通道。
    private let lane: RpcLane
    // sequence：测试驱动为入站请求生成关联标识的原子序列。
    private let sequence = AtomicInt64(1)
    /**
     * 复制目标配置并改为被测客户端回调端口，创建独立请求通道。
     * @param config 被测 SDK 客户端的配置，驱动使用其回调地址发送调度。
     */
    init(config: ClientConfig) {
        this.config = config
        // target：指向被测客户端回调端口的独立传输配置。
        let target = config.snapshot()
        target.serverPort = config.port
        target.rpcTimeoutSeconds = 5
        lane = RpcLane(target, ClientLogger(target), "test-driver")
    }
    /**
     * 构造包含身份、静态分片和超时字段的调度请求，发给被测客户端。
     * @param taskId 批次内的任务执行标识。
     * @param jobId 服务端任务标识，使用 64 位整数保持精度。
     * @param batchId 当前操作的任务批次标识。
     * @param parallel 测试调度请求中的服务端批次并发数。
     * @param executor 测试请求指定的业务执行器名称。
     * @param timeout 本次测试请求的任务执行超时，单位秒。
     */
    func dispatch(taskId: Int64, jobId: Int64, batchId: Int64, parallel!: Int64 = 1, executor!: String = "work",
        timeout!: Int64 = 60): Bool {
        // payload：当前测试或 RPC 请求使用的 JSON 负载。
        let payload = jsonObject(
            [("namespaceId", JsonString(config.namespaceId)), ("groupName", JsonString(config.groupName)),
                ("jobId", JsonInt(jobId)), ("taskBatchId", JsonInt(batchId)), ("taskId", JsonInt(taskId)),
                ("taskType", JsonInt(3)), ("executorType", JsonInt(3)), ("executorInfo", JsonString(executor)),
                ("executorTimeout", JsonInt(timeout)), ("parallelNum", JsonInt(parallel)), ("retryCount", JsonInt(0)),
                ("retryScene", JsonInt(0)), ("retryStatus", JsonBool(false)),
                ("shardingIndex", JsonInt(taskId % max(1, parallel))), ("shardingTotal", JsonInt(parallel)),
                ("argsStr", JsonString("{\"jobParams\":{\"recordId\":1}}"))])
        return send("/job/dispatch/v1", payload)
    }
    /**
     * 通过被测客户端的停止回调接口，发送带分组和批次身份的请求。
     * @param batchId 当前操作的任务批次标识。
     */
    func stop(batchId: Int64): Bool {
        return send("/job/stop/v1",
            jsonObject([("groupName", JsonString(config.groupName)), ("taskBatchId", JsonInt(batchId))]))
    }
    /**
     * 关闭测试驱动持有的复用请求通道。
     */
    func close(): Unit {
        lane.close()
    }
    /**
     * 通过真实 HTTP/2 通道发送认证请求，将应用拒绝转为 false。
     * @param uri SnailJob RPC 业务路径。
     * @param payload 当前测试或 RPC 请求使用的 JSON 负载。
     */
    private func send(uri: String, payload: JsonObject): Bool {
        // request：当前处理的调度或 RPC 请求。
        let request = RpcRequest()
        request.reqId = sequence.fetchAdd(1)
        request.uri = uri
        request.headers["SJ-TOKEN"] = config.token
        request.body = JsonArray([payload]).toJsonString()
        try {
            return lane.call(request).data == "true"
        } catch (_: RpcRejectedException) {
            return false
        }
    }
}

/**
 * 在截止时间内轮询异步条件，超时后报告相应测试断言。
 * @param condition 判断异步测试是否达到预期状态的回调。
 * @param message 业务执行说明、日志消息或协议错误文本。
 * @param seconds 等待时长或超时上限，单位秒。
 */
func awaitRuntime(condition: () -> Bool, message: String, seconds!: Int64 = 15): Unit {
    // until：等待操作的截止时刻。
    let until = DateTime.now() + Duration.second * seconds
    while (!condition() && DateTime.now() < until) {
        sleep(Duration.millisecond * 10)
    }
    check(condition(), message)
}

/**
 * 创建不经过网络的调度器单元测试任务和业务上下文。
 * @param id 本用例生成的唯一任务标识。
 * @param jobId 服务端任务标识，使用 64 位整数保持精度。
 * @param batchId 当前操作的任务批次标识。
 * @param parallel 测试调度请求中的服务端批次并发数。
 */
func schedulerTask(id: Int64, jobId: Int64, batchId: Int64, parallel!: Int64 = 1): TaskExecution {
    // raw：保留完整协议字段的原始 JSON 请求。
    let raw = jsonObject(
        [("jobId", JsonInt(jobId)), ("taskBatchId", JsonInt(batchId)), ("taskId", JsonInt(id)), ("taskType", JsonInt(3)),
            ("executorInfo", JsonString("work")), ("executorTimeout", JsonInt(60)), ("parallelNum", JsonInt(parallel))])
    // request：当前处理的调度或 RPC 请求。
    let request = DispatchRequest(raw)
    return TaskExecution(request, JobContext(request, {_, _, _, _ => ()}))
}
