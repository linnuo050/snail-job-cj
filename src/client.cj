package snailjob

import snailjob_h2c.*
import std.collection.*
import std.net.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*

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
     */
    public init(config: ClientConfig) {
        config.validate()
        this.config = config.snapshot()
        logger = ClientLogger(this.config)
        // cj 前缀标识仓颉实现，协议执行器类型沿用 Go（3）。
        // hostId：带 cj 前缀的客户端实例标识。
        let hostId = "cj-${DateTime.now().toUnixTimeStamp().toNanoseconds()}"
        telemetry = ClientTelemetry(this.config, logger)
        transport = RpcTransport(this.config, hostId, telemetry: Some(telemetry))
        runtime = TaskRuntime(this.config, transport, logger, telemetry)
    }

    /**
     * 注册非空且唯一的业务执行器，客户端启动后不可再注册。
     * @param name 服务端配置与本地注册必须一致的执行器名称。
     * @param handler 业务处理函数，可并发调用，须配合上下文取消。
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
     */
    public func start(): Unit {
        synchronized(mutex) {
            if (runtime.executorNames().isEmpty()) {
                throw IllegalStateException("Register at least one executor")
            }
            if (!started.compareAndSwap(false, true)) {
                throw IllegalStateException("Client can only start once")
            }
        }
        try {
            // 监听端口只绑定一次，监听或配置错误不进入注册重试。
            // ready：监听端口绑定成功标记，由 afterBind 回调设置。
            let ready = AtomicBool(false)
            // listenerExited：监听线程退出标记，防止启动过程误判就绪。
            let listenerExited = AtomicBool(false)
            synchronized(mutex) {
                if (stopping.load()) {
                    throw IllegalStateException("Client startup cancelled")
                }
                // socket：本机回调监听端口的 TCP 服务端套接字。
                let socket = TcpServerSocket(bindAt: IPSocketAddress(config.bindHost, config.port))
                // listener：已经构建的本地 HTTP/2 监听服务。
                let listener = try {
                    // 显式关闭地址复用，使用统一套接字 API 保持监听端口独占策略。
                    socket.reuseAddress = false
                    ServerBuilder()
                        .listener(socket)
                        .logger(TransportLogBridge(logger))
                        .maxRequestBodySize(MAX_RPC_BYTES + GRPC_FRAME_HEADER_BYTES)
                        .readTimeout(Duration.second * config.rpcTimeoutSeconds)
                        .writeTimeout(Duration.second * config.rpcTimeoutSeconds)
                        .afterBind({=> ready.store(true)})
                        .build()
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
                    socket.close()
                    throw e
                }
                server = listener
                // 回调参数：ctx 为 当前入站 HTTP/2 请求与响应构建上下文。
                listener.distributor.register(GRPC_METHOD, FuncHandler({ctx => handleRpc(ctx)}))
                listenerWorker = spawn {
                    try {
                        listener.serve()
                    } catch (e: Exception) {
                        // e：当前捕获的异常，记录前须经过脱敏。
                        localError("Client listener failed", e)
                    } finally {
                        listenerExited.store(true)
                    }
                }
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
            retryStartup(
                config,
                logger,
                {=> stopping.load()},
                {
                    =>
                        heartbeat()
                        if (stopping.load() || listenerExited.load()) {
                            throw IllegalArgumentException("Client startup cancelled or listener closed")
                        }
                        registerExecutors()
                },
                // 回调参数：seconds 为 本次启动重试的等待秒数。
                {seconds => waitStartupRetry(seconds, {=> stopping.load()})}
            )
            synchronized(mutex) {
                if (stopping.load() || listenerExited.load()) {
                    throw IllegalStateException("Client startup cancelled or listener closed")
                }
                heartbeatWorker = spawn {heartbeatLoop()}
                runtime.start()
                telemetry.start({=> runtime.metrics()})
            }
            logger.log(ClientLogLevel.Info,
                "Registered client ${transport.hostId} at ${config.advertiseHost}:${config.port}")
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            // 即使尚未创建后台线程，关闭流程也回收已经建立的启动资源。
            close()
            throw e
        }
    }

    /**
     * 停止接收及心跳，取消任务并等待宽限窗口，然后关闭连接并等待后台线程和最后告警投递。
     */
    public func close(): Unit {
        // 与启动创建监听器及线程的操作串行，防止关闭后又创建资源。
        synchronized(mutex) {
            if (!started.load() || !stopping.compareAndSwap(false, true)) {
                return
            }
        }
        // listener：已经构建的本地 HTTP/2 监听服务。
        if (let Some(listener) <- server) {
            listener.close()
        }
        runtime.stop()
        transport.close()
        heartbeatWorker?.get()
        runtime.join()
        listenerWorker?.get()
        telemetry.close()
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
            if (DateTime.now() >= next) {
                try {
                    heartbeat()
                    registerExecutors()
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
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
     * 通过统一日志器记录错误，确保认证信息被脱敏。
     * @param operation 本次失败操作的名称，用于本地错误日志。
     * @param error 当前捕获的异常对象。
     */
    private func localError(operation: String, error: Exception): Unit {
        logger.log(ClientLogLevel.Error, operation, detail: error.message)
    }
}
