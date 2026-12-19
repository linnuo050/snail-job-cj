package snailjob

import snailjob_h2c.{FuncHandler, HttpContext, Server, ServerBuilder}
import std.collection.ArrayList
import std.net.{IPSocketAddress, TcpServerSocket}
import std.sync.{AtomicBool, Mutex}
import std.time.DateTime
import stdx.encoding.json.{JsonArray, JsonString, JsonValue}

/**
 * 仓颉任务客户端入口。启动前注册执行器，调度时刻与业务失败重试由服务端决定。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class SnailJobClient {
    // config：客户端配置，构造客户端时复制为独立快照。
    private let config: ClientConfig
    // transport：复用控制与数据连接的 RPC 传输层。
    private let transport: RpcTransport
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    private let logger: ClientLogger
    // telemetry：任务、通信及告警的监控计数器。
    private let telemetry: ClientTelemetry
    // runtime：负责接收、调度和结束任务的运行时。
    private let runtime: TaskRuntime
    // lifecycle：独立维护生命周期和通信健康，不承载任务调度。
    private let lifecycle: ClientLifecycle
    // mutex：串行保护执行器注册、启停状态转换及监听和后台线程创建。
    private let mutex = Mutex()
    // started：是否已尝试启动，用于禁止重复启动同一实例。
    private let started = AtomicBool(false)
    // stopping：关闭阶段标记，用于中断启动等待和心跳循环。
    private let stopping = AtomicBool(false)
    // server：接收服务端任务与停止回调的本地 HTTP/2 监听服务。
    private var server: ?Server = None
    // listenerWorker：回调监听服务的后台执行句柄。
    private var listenerWorker: ?Future<Unit> = None
    // heartbeatWorker：周期心跳及执行器同步的后台执行句柄。
    private var heartbeatWorker: ?Future<Unit> = None

    /**
     * 校验并复制业务配置，创建日志、监控、双通道传输及任务运行时，尚不建立监听。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @throws IllegalArgumentException 配置字段为空、范围非法或标签不满足协议限制。
     */
    public init(config: ClientConfig) {
        config.validate()
        this.config = config.snapshot()
        logger = ClientLogger(this.config)
        // hostId：以 cj- 开头的客户端实例标识，协议执行器类型沿用 Go（3）。
        let hostId = "cj-${DateTime.now().toUnixTimeStamp().toNanoseconds()}"
        telemetry = ClientTelemetry(this.config, logger)
        transport = RpcTransport(this.config, hostId, telemetry: Some(telemetry))
        lifecycle = ClientLifecycle(this.config)
        runtime = TaskRuntime(this.config, transport, logger, telemetry, lifecycle)
    }

    /**
     * 注册非空且唯一的业务执行器，客户端启动后不可再注册。
     * @param name 服务端配置与本地注册必须一致的执行器名称。
     * @param handler 业务处理函数，可并发调用，须配合上下文取消。
     * @throws IllegalStateException 客户端已经尝试启动。
     * @throws IllegalArgumentException 执行器名称为空或重复。
     */
    public func register(name: String, handler: JobHandler): Unit {
        synchronized(mutex) {
            if (started.load()) {
                throw IllegalStateException("Register executors before start")
            }
            runtime.register(name, handler)
        }
    }

    /**
     * 同步完成端口绑定、首次心跳和执行器注册；成功后开启后台线程，失败时释放资源。
     * @throws IllegalStateException 执行器未注册、重复启动、启动被取消或注册重试耗尽。
     * @throws Exception 回调监听资源创建或启动失败，已创建资源由关闭流程回收。
     */
    public func start(): Unit {
        claimStart()
        try {
            // listenerExited：本次监听线程是否退出，贯穿启动各阶段。
            let listenerExited = AtomicBool(false)
            startListener(listenerExited)
            runtime.prepare()
            registerClient(listenerExited)
            startWorkers(listenerExited)
            logger.log(ClientLogLevel.Info,
                "Registered client ${transport.hostId} at ${config.advertiseHost}:${config.port}")
        } catch (e: Exception) {
            // e：保留启动原始异常，关闭失败另外记录，不覆盖主要失败原因。
            if (!stopping.load()) {
                lifecycle.fail()
            }
            try {
                close()
            } catch (cleanup: Exception) {
                localError("Startup cleanup", cleanup)
            }
            throw e
        }
    }

    /**
     * 在生命周期锁内检查执行器并占用唯一启动机会。
     * @throws IllegalStateException 未注册执行器或该实例已经尝试启动。
     */
    private func claimStart(): Unit {
        synchronized(mutex) {
            if (runtime.executorNames().isEmpty()) {
                throw IllegalStateException("Register at least one executor")
            }
            if (!started.compareAndSwap(false, true)) {
                throw IllegalStateException("Client can only start once")
            }
            lifecycle.beginStart()
        }
    }

    /**
     * 在生命周期锁内创建并启动回调监听，等待就绪后再进入远程注册。
     * @param listenerExited 监听线程退出标记，由监听线程在退出时设置。
     * @throws IllegalStateException 启动被取消或监听未能就绪。
     * @throws Exception 本机监听资源初始化失败。
     */
    private func startListener(listenerExited: AtomicBool): Unit {
        synchronized(mutex) {
            if (stopping.load()) {
                throw IllegalStateException("Client startup cancelled")
            }
            // ready：仅用于本次监听启动的绑定完成信号。
            let ready = AtomicBool(false)
            // listener：已创建但尚未开始服务的回调监听实例。
            let listener = createListener(ready)
            server = listener
            // ctx：服务端本次调用携带的 HTTP/2 请求上下文。
            listener.distributor.register(GRPC_METHOD, FuncHandler({ctx => handleRpc(ctx)}))
            listenerWorker = spawn {
                try {
                    listener.serve()
                } catch (e: Exception) {
                    // e：监听线程异常，经统一日志器脱敏后记录。
                    localError("Client listener failed", e)
                } finally {
                    lifecycle.listenerEnded()
                    if (!stopping.load()) {
                        // 监听意外退出时先停止接收和写入，再允许新进程接管同一目录。
                        try {
                            runtime.stop()
                            runtime.join()
                        } catch (failure: Exception) {
                            localError("Listener shutdown", failure)
                        }
                        try {
                            runtime.closeStore()
                        } catch (failure: Exception) {
                            localError("Listener store close", failure)
                        }
                    }
                    listenerExited.store(true)
                }
            }
            waitForListener(ready, listenerExited)
        }
    }

    /**
     * 创建回调监听器；构建失败时关闭尚未交给监听器管理的套接字。
     * @param ready 由监听器绑定回调设置的就绪标记。
     * @throws Exception 地址、端口或监听器配置无法完成初始化。
     */
    private func createListener(ready: AtomicBool): Server {
        // socket：本机回调端口套接字，构建成功后交给监听器管理。
        let socket = TcpServerSocket(bindAt: IPSocketAddress(config.bindHost, config.port))
        try {
            socket.reuseAddress = false
            return ServerBuilder()
                .listener(socket)
                .logger(TransportLogBridge(logger))
                .maxRequestBodySize(MAX_RPC_BYTES + GRPC_FRAME_HEADER_BYTES)
                .readTimeout(Duration.second * config.rpcTimeoutSeconds)
                .writeTimeout(Duration.second * config.rpcTimeoutSeconds)
                .afterBind(
                    {
                        =>
                            lifecycle.listenerBound()
                            ready.store(true)
                    }
                )
                .build()
        } catch (e: Exception) {
            // e：监听器尚未接管套接字时的构建异常。
            socket.close()
            throw e
        }
    }

    /**
     * 等待本次监听绑定完成；调用方持有生命周期锁以串行化资源创建与关闭。
     * @param ready 监听绑定完成标记。
     * @param listenerExited 监听线程是否已经退出。
     * @throws IllegalStateException 监听线程提前退出或未在等待窗口内完成绑定。
     */
    private func waitForListener(ready: AtomicBool, listenerExited: AtomicBool): Unit {
        for (_ in 0..LISTENER_READY_MAX_POLLS) {
            if (ready.load() || listenerExited.load()) {
                break
            }
            sleep(Duration.millisecond * LISTENER_READY_POLL_MILLISECONDS)
        }
        if (!ready.load() || listenerExited.load()) {
            throw IllegalStateException("Client listener failed to start")
        }
    }

    /**
     * 按启动重试策略完成首次心跳与执行器注册。
     * @param listenerExited 监听线程退出标记，避免注册已经失效的回调地址。
     * @throws IllegalStateException 启动被取消、被服务端拒绝或重试次数耗尽。
     */
    private func registerClient(listenerExited: AtomicBool): Unit {
        retryStartup(
            config,
            logger,
            {=> stopping.load()},
            {
                => registerAttempt(listenerExited)
            },
            // seconds：本次可被关闭信号打断的重试等待秒数。
            {seconds => waitStartupRetry(seconds, {=> stopping.load()})}
        )
    }

    /**
     * 执行一次启动心跳和执行器注册，由外层重试器统一转换失败。
     * @param listenerExited 本次监听线程退出标记。
     * @throws IllegalArgumentException 注册过程中客户端已关闭或监听线程退出。
     * @throws Exception 心跳或执行器同步通信失败。
     */
    private func registerAttempt(listenerExited: AtomicBool): Unit {
        heartbeat()
        if (stopping.load() || listenerExited.load()) {
            throw IllegalArgumentException("Client startup cancelled or listener closed")
        }
        registerExecutors()
        lifecycle.registered()
    }

    /**
     * 注册成功后在生命周期锁内启动心跳、任务运行时和监控线程。
     * @param listenerExited 监听线程退出标记。
     * @throws IllegalStateException 启动被取消或监听已经退出。
     * @throws Exception 后台线程创建失败。
     */
    private func startWorkers(listenerExited: AtomicBool): Unit {
        synchronized(mutex) {
            if (stopping.load() || listenerExited.load()) {
                throw IllegalStateException("Client startup cancelled or listener closed")
            }
            heartbeatWorker = spawn {heartbeatLoop()}
            runtime.start()
            telemetry.start({=> runtime.metrics()})
            lifecycle.started()
        }
    }

    /**
     * 停止接收及心跳，取消任务并等待宽限窗口，然后关闭连接并等待后台线程和最后告警投递。
     * @throws Exception 关闭监听资源或等待后台线程时发生未被隔离的异常。
     */
    public func close(): Unit {
        synchronized(mutex) {
            if (!stopping.compareAndSwap(false, true)) {
                return
            }
            started.store(true)
            lifecycle.beginClose()
        }
        // failure：首个关闭异常，其他资源仍依次回收。
        var failure: ?Exception = None
        // actions：先停任务和投递，再关存储，最后释放用于目录占用保护的回调端口。
        let actions: Array<() -> Unit> = [
            {=> runtime.stop()},
            {=> transport.close()},
            {
                =>
                    heartbeatWorker?.get()
                    ()
            },
            {=> runtime.join()},
            {=> telemetry.close()},
            {=> runtime.closeStore()},
            {
                =>
                    server?.close()
                    ()
            },
            {
                =>
                    listenerWorker?.get()
                    ()
            }
        ]
        for (action in actions) {
            try {
                action()
            } catch (error: Exception) {
                if (failure.isNone()) {
                    failure = error
                }
                lifecycle.fail()
            }
        }
        lifecycle.closed()
        if (let Some(error) <- failure) {
            throw error
        }
    }

    /**
     * 主动暂停新任务接收，心跳、已接收任务和结果补报继续运行。
     * @throws IllegalStateException 客户端尚未运行、已失败或正在关闭。
     */
    public func pause(): Unit {
        synchronized(mutex) {
            lifecycle.pause()
            runtime.pause()
        }
    }

    /**
     * 解除主动暂停；实际就绪状态仍受通信、存储和容量约束。
     * @throws IllegalStateException 客户端尚未运行、已失败或正在关闭。
     */
    public func resume(): Unit {
        synchronized(mutex) {
            lifecycle.resume()
            runtime.resume()
        }
    }

    /**
     * 暂停接收后等待现有任务、结果及日志排空，不强制取消业务。
     * @param timeoutSeconds 等待秒数，允许零秒立即检查。
     * @return 已排空且仍保持暂停返回 true；超时、恢复或关闭返回 false。
     * @throws IllegalArgumentException 等待秒数不在允许范围内。
     * @throws IllegalStateException 客户端不处于运行或暂停状态。
     */
    public func drain(timeoutSeconds!: Int64 = DEFAULT_DRAIN_TIMEOUT_SECONDS): Bool {
        if (timeoutSeconds < 0 || timeoutSeconds > MAX_DRAIN_TIMEOUT_SECONDS) {
            throw IllegalArgumentException("Invalid drain timeout")
        }
        pause()
        return runtime.awaitDrain(timeoutSeconds)
    }

    /** 取得生命周期、就绪、通信、存储及排空快照，不内置 HTTP 探针端口。 */
    public func health(): ClientHealth {
        runtime.health()
    }

    /**
     * 取得线程安全的指标快照，启动前、运行中及关闭后均可调用，不含任务参数和凭据。
     * @return 不含任务参数和认证信息的不可变指标快照。
     */
    public func metrics(): ClientMetrics {
        return runtime.metrics()
    }

    /**
     * 发送心跳并复用控制连接。
     */
    private func heartbeat(): Unit {
        transport.call("/beat", JsonString("PING"))
        ()
    }

    /**
     * 将当前执行器列表同步到服务端并复用控制连接。
     */
    private func registerExecutors(): Unit {
        // executors：待同步到服务端的执行器名称列表。
        let executors = ArrayList<JsonValue>()
        // name：服务端配置与本地注册必须一致的执行器名称。
        for (name in runtime.executorNames()) {
            executors.add(jsonObject([("executorInfo", JsonString(name))]))
        }
        transport.call("/register/job/executors", JsonArray(executors))
    }

    /**
     * 按间隔心跳并同步执行器，失败记录监控指标，后续周期继续尝试。
     */
    private func heartbeatLoop(): Unit {
        // next：下一次心跳及执行器同步的截止时刻。
        var next = DateTime.now() + Duration.second * config.heartbeatSeconds
        while (!stopping.load()) {
            if (!lifecycle.listenerHealthy()) {
                break
            }
            if (DateTime.now() >= next) {
                try {
                    heartbeat()
                    registerExecutors()
                    lifecycle.registered()
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
                    lifecycle.communicationFailed()
                    telemetry.heartbeatFailures.fetchAdd(1)
                    telemetry.signal("heartbeat_failed", "Client heartbeat or executor registration failed")
                    localError("Heartbeat/register", e)
                }
                next = DateTime.now() + Duration.second * config.heartbeatSeconds
            }
            sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
        }
    }

    /**
     * 校验回调认证和参数，分派任务或停止指令，再封装 gRPC 响应。
     * @param ctx 当前入站 HTTP/2 请求与响应构建上下文。
     */
    private func handleRpc(ctx: HttpContext): Unit {
        // response：返回给服务端的 RPC 确认，关联原始请求标识。
        let response = RpcResponse()
        try {
            dispatchRpc(ctx, response)
            response.status = RPC_STATUS_ACCEPTED
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            response.status = RPC_STATUS_REJECTED
            response.message = e.message.replace(config.token, "[redacted]")
            response.data = "false"
        }
        ctx
            .responseBuilder
            .status(HTTP_STATUS_OK)
            .header("content-type", "application/grpc")
            .header("trailer", "grpc-status")
            .body(grpcFrame(encodeResponse(response)))
            .trailer("grpc-status", GRPC_STATUS_OK)
    }

    /**
     * 解析并校验回调请求，写入业务响应；调用方负责转换拒绝异常。
     * @param ctx 本次 HTTP/2 请求上下文。
     * @param response 待写入关联标识及业务返回值的 RPC 响应。
     * @throws IllegalArgumentException 请求方法、认证、参数或业务路径不合法。
     * @throws IllegalStateException 客户端状态或任务容量不允许接收本次调度。
     * @throws Exception 请求读取或消息解码失败。
     */
    private func dispatchRpc(ctx: HttpContext, response: RpcResponse): Unit {
        if (ctx.request.method != "POST" ||
            !(ctx.request.headers.getFirst("content-type") ?? "").startsWith("application/grpc")) {
            throw IllegalArgumentException("Expected a gRPC POST")
        }
        // request：已完成 gRPC 解帧及 protobuf 解码的服务端请求。
        let request = decodeRequest(readRpcBody(ctx.request.body))
        response.reqId = request.reqId
        if ((request.headers.get("SJ-TOKEN") ?? "") != config.token) {
            throw IllegalArgumentException("Invalid dispatch token")
        }
        // arguments：RPC 请求体中的参数数组。
        let arguments = (JsonValue.fromStr(request.body) as JsonArray) ?? throw IllegalArgumentException(
            "Expected RPC argument array")
        if (arguments.size() == 0) {
            throw IllegalArgumentException("Missing RPC argument")
        }
        // argument：从 RPC 参数数组取出的首个对象。
        let argument = objectValue(arguments[0])
        match (request.uri) {
            case "/job/dispatch/v1" => response.data = runtime.dispatch(DispatchRequest(argument)).toString()
            case "/job/stop/v1" =>
                runtime.stopBatch(argument)
                response.data = "true"
            case "/sync/version" => response.data = "null"
            case _ => throw IllegalArgumentException("Unsupported RPC URI")
        }
    }

    /**
     * 通过统一日志器记录错误，确保认证信息被脱敏。
     * @param operation 本次失败操作的名称，用于本地错误日志。
     * @param error 当前捕获的异常对象。
     */
    private func localError(operation: String, error: Exception): Unit {
        logger.log(ClientLogLevel.Error, operation, detail: error.message)
    }
}
