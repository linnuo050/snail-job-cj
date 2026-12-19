package snailjob

import snailjob_h2c.{Client, ClientBuilder, HttpRequestBuilder, Protocol}
import std.collection.HashMap
import std.net.TcpSocket
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import stdx.encoding.json.{JsonArray, JsonValue}

/**
 * 串行复用一条 HTTP/2 连接的通道。失败 RPC 不透明重放，由调用方决定是否重试。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RpcLane {
    // config：客户端配置，构造客户端时复制为独立快照。
    private let config: ClientConfig
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    private let logger: ClientLogger
    // name：当前复用连接通道的标识，用于区分 control 和 data。
    private let name: String
    // telemetry：任务、通信及告警的监控计数器。
    private let telemetry: ?ClientTelemetry
    // connected：本通道是否曾成功建连，用于区分首次连接和重连。
    private let connected = AtomicBool(false)
    // mutex：串行保护单通道 RPC、连接创建与关闭，避免复用会话交叉消费响应。
    private let mutex = Mutex()
    // closed：传输关闭标记，禁止关闭后再次发起请求。
    private let closed = AtomicBool(false)
    // client：通道当前复用的 HTTP/2 客户端会话。
    private var client: ?Client = None

    /**
     * 保存复用通道依赖及名称，首次调用时才建立连接。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @param logger 负责日志过滤、脱敏和本地输出的适配器。
     * @param name 当前复用连接通道的标识，用于区分 control 和 data。
     * @param telemetry 任务、通信及告警的监控计数器。
     */
    init(config: ClientConfig, logger: ClientLogger, name: String, telemetry!: ?ClientTelemetry = None) {
        this.config = config
        this.logger = logger
        this.name = name
        this.telemetry = telemetry
    }

    /**
     * 建立禁用代理、重定向及推送的 h2c 会话，设置握手与读写超时。
     */
    private func connect(): Client {
        return ClientBuilder()
            .noProxy()
            .autoRedirect(false)
            .enablePush(false)
            .logger(TransportLogBridge(logger))
            .connector(
                {
                    // address：HTTP/2 连接器提供的目标套接字地址。
                    address =>
                        // socket：连接服务端 gRPC 端口的 TCP 客户端套接字。
                        let socket = TcpSocket(address)
                        try {
                            socket.connect(timeout: Duration.second * config.rpcTimeoutSeconds)
                            // monitor：可选监控计数器，仅在存在时记录通信事件。
                            if (let Some(monitor) <- telemetry) {
                                monitor.rpcConnections.fetchAdd(1)
                                if (!connected.compareAndSwap(false, true)) {
                                    monitor.rpcReconnects.fetchAdd(1)
                                }
                            }
                            logger.log(ClientLogLevel.Debug, "RPC TCP connected (${name})", scope: "snailjob.transport")
                            // 同时限制 HTTP/2 前言握手时长，握手后由各条流的计时器控制单次 RPC。
                            socket.readTimeout = Duration.second * config.rpcTimeoutSeconds
                            socket.writeTimeout = Duration.second * config.rpcTimeoutSeconds
                            socket
                        } catch (e: Exception) {
                            // e：当前捕获的异常，记录前须经过脱敏。
                            socket.close()
                            throw e
                        }
                }
            )
            .readTimeout(Duration.second * config.rpcTimeoutSeconds)
            .writeTimeout(Duration.second * config.rpcTimeoutSeconds)
            .build()
    }

    /**
     * 在通道锁内复用会话发送请求，并校验协议及应用响应状态。
     * @param request 待发送且带关联标识的 RPC 请求。
     * @throws IllegalStateException 通道已关闭，或响应状态及关联标识非法。
     * @throws RpcRejectedException 服务端应用、认证或权限明确拒绝请求。
     * @throws Exception 底层通信或消息编解码失败。
     */
    func call(request: RpcRequest): RpcResponse {
        if (closed.load()) {
            throw IllegalStateException("RPC transport is closed")
        }
        synchronized(mutex) {
            if (closed.load()) {
                throw IllegalStateException("RPC transport is closed")
            }
            // session：本次 RPC 独占使用的可复用 HTTP/2 会话。
            let session = currentSession()
            // response：已经通过协议及应用状态校验的 RPC 响应。
            let response = try {
                send(session, request)
            } catch (e: Exception) {
                // e：当前捕获的异常，记录前须经过脱敏。
                // 丢弃失败或未完整消费的会话，防止影响下一次请求。
                client = None
                try {
                    session.close()
                } catch (_: Exception) {
                    ()
                }
                throw e
            }
            // 应用级拒绝不表示连接损坏，允许后续请求继续复用。
            if (response.status != RPC_STATUS_ACCEPTED) {
                throw RpcRejectedException("RPC rejected ${request.uri}: ${logger.sanitize(response.message)}")
            }
            return response
        }
    }

    /**
     * 取得或创建复用会话；调用方必须持有通道互斥锁。
     * @throws Exception HTTP/2 会话无法完成初始化。
     */
    private func currentSession(): Client {
        return match (client) {
            // value：当前存在或刚创建的 HTTP/2 客户端会话。
            case Some(value) => value
            case None =>
                // value：当前存在或刚创建的 HTTP/2 客户端会话。
                let value = connect()
                client = value
                value
        }
    }

    /**
     * 发送一条 unary 请求并校验 HTTP、gRPC 及关联标识；调用方持有通道互斥锁。
     * @param session 本次 RPC 独占使用的复用会话。
     * @param request 待编码发送的请求。
     * @throws RpcRejectedException 服务端返回认证或权限拒绝。
     * @throws IllegalStateException HTTP、gRPC 或关联标识校验失败。
     * @throws Exception 底层连接、消息读写或编解码失败。
     */
    private func send(session: Client, request: RpcRequest): RpcResponse {
        // httpRequest：封装 gRPC 帧和协议头的 HTTP/2 请求。
        let httpRequest = HttpRequestBuilder()
            .url("http://${config.serverHost}:${config.serverPort}${GRPC_METHOD}")
            .version(Protocol.HTTP2_0)
            .post()
            .header("content-type", "application/grpc")
            .header("te", "trailers")
            .header("grpc-timeout", "${config.rpcTimeoutSeconds}S")
            .body(grpcFrame(encodeRequest(request)))
            .build()
        // httpResponse：HTTP/2 响应，读取后还须检查 gRPC 尾部状态。
        let httpResponse = session.send(httpRequest)
        if (httpResponse.status == HTTP_STATUS_UNAUTHORIZED || httpResponse.status == HTTP_STATUS_FORBIDDEN) {
            throw RpcRejectedException("RPC HTTP status ${httpResponse.status}")
        }
        if (httpResponse.status != HTTP_STATUS_OK) {
            throw IllegalStateException("RPC HTTP status ${httpResponse.status}")
        }
        // data：从响应流中有界读取并去掉 gRPC 帧头的 protobuf 字节。
        let data = readRpcBody(httpResponse.body)
        // status：响应头或尾部携带的 gRPC 状态码字符串。
        let status = httpResponse.trailers.getFirst("grpc-status") ?? httpResponse.headers.getFirst("grpc-status") ??
            "missing"
        if (status == GRPC_STATUS_PERMISSION_DENIED || status == GRPC_STATUS_UNAUTHENTICATED) {
            throw RpcRejectedException("gRPC status ${status}")
        }
        if (status != GRPC_STATUS_OK) {
            throw IllegalStateException("gRPC status ${status}")
        }
        // decoded：解码后待校验关联标识的 RPC 响应。
        let decoded = decodeResponse(data)
        if (decoded.reqId != request.reqId) {
            throw IllegalStateException("RPC request ID mismatch")
        }
        return decoded
    }

    /**
     * 关闭本通道，等待当前调用结束后释放复用会话。
     */
    func close(): Unit {
        closed.store(true)
        synchronized(mutex) {
            // session：本次 RPC 独占使用的可复用 HTTP/2 会话。
            if (let Some(session) <- client) {
                client = None
                try {
                    session.close()
                } catch (_: Exception) {
                    ()
                }
            }
        }
    }
}

/**
 * 控制和数据采用独立持久连接，避免日志或结果上传占用心跳连接，稳态最多两条主动连接。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RpcTransport {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config: ClientConfig
    // identity：首次通信前允许从结果目录恢复的客户端实例标识。
    private var identity: String
    // identityMutex：串行化首次身份恢复与请求关联标识分配。
    private let identityMutex = Mutex()
    // requestSequence：为每次 RPC 生成关联标识的原子序列。
    private let requestSequence = AtomicInt64(1)
    // control：专供心跳和执行器同步使用的持久连接通道。
    private let control: RpcLane
    // data：结果和日志共用的数据连接，与控制连接隔离。
    private let data: RpcLane
    // encodedLabels：合并保留标签后的 JSON，构造时一次生成。
    private let encodedLabels: String
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    private let logger: ClientLogger
    // telemetry：任务、通信及告警的监控计数器。
    private let telemetry: ?ClientTelemetry

    /**
     * 创建独立的控制和数据通道，预先编码标签，首次请求时建立连接。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @param hostId 带 cj 前缀的客户端实例标识。
     * @param telemetry 任务、通信及告警的监控计数器。
     */
    init(config: ClientConfig, hostId: String, telemetry!: ?ClientTelemetry = None) {
        this.config = config
        identity = hostId
        this.telemetry = telemetry
        logger = ClientLogger(config)
        control = RpcLane(config, logger, "control", telemetry: telemetry)
        data = RpcLane(config, logger, "data", telemetry: telemetry)
        encodedLabels = config.effectiveLabels()
    }

    /** 客户端当前实例标识，持久化模式下在首次通信前恢复。 */
    prop hostId: String {
        get() {
            synchronized(identityMutex) {
                return identity
            }
        }
    }

    /**
     * 从独占结果目录恢复实例身份，通信开始后不允许再修改。
     * @param hostId 目录中已经校验的稳定实例标识。
     * @throws IllegalStateException 已经分配过 RPC 关联标识。
     */
    func restoreHostId(hostId: String): Unit {
        synchronized(identityMutex) {
            if (requestSequence.load() != 1) {
                throw IllegalStateException("Cannot change an active client identity")
            }
            identity = hostId
        }
    }

    /**
     * 分配请求标识、封装元数据并选择控制或数据通道。
     * @param uri 心跳、注册、结果或日志的 SnailJob 业务路径。
     * @param payload 当前 RPC 的单个 JSON 参数，发送时包装为数组。
     */
    func call(uri: String, payload: JsonValue): RpcResponse {
        // request：待发送且带关联标识的 RPC 请求。
        let request = RpcRequest()
        request.uri = uri
        request.body = JsonArray([payload]).toString()
        request.headers = HashMap<String, String>(
            [("host-ip", config.advertiseHost), ("host-port", config.port.toString()), ("namespace", config.namespaceId),
                ("group-name", config.groupName), ("token", config.token), ("version", CLIENT_METADATA_VERSION),
                ("system-version", SERVER_PROTOCOL_VERSION), ("executor-type", EXECUTOR_TYPE_GO.toString()),
                ("label", encodedLabels)])
        synchronized(identityMutex) {
            request.reqId = requestSequence.fetchAdd(1)
            request.headers["host-id"] = identity
        }
        // response：已经通过协议及应用状态校验的 RPC 响应。
        let response = try {
            if (uri == "/beat" || uri == "/register/job/executors") {
                control.call(request)
            } else {
                data.call(request)
            }
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            // monitor：可选监控计数器，仅在存在时记录通信事件。
            if (let Some(monitor) <- telemetry) {
                monitor.rpcFailures.fetchAdd(1)
            }
            throw e
        }
        logger.log(ClientLogLevel.Debug, "RPC accepted uri=${uri} reqId=${request.reqId}", scope: "snailjob.transport")
        return response
    }
    /**
     * 依次关闭控制和数据通道，等待各通道当前调用结束。
     */
    func close(): Unit {
        control.close()
        data.close()
    }
}
