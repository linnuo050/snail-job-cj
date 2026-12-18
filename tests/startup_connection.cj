package snailjob

import snailjob_h2c.{FuncHandler, HttpContext, ServerBuilder}
import std.net.{IPSocketAddress, TcpServerSocket}
import std.sync.{AtomicBool, AtomicInt64}
import std.time.DateTime

/**
 * 临时绑定系统端口后释放，取得启动测试用的空闲端口。
 */
func unusedStartupPort(): UInt16 {
    // socket：当前连接或监听使用的 TCP 套接字。
    let socket = TcpServerSocket(bindAt: IPSocketAddress("127.0.0.1", 0))
    try {
        socket.bind()
        return ((socket.localAddress as IPSocketAddress) ?? throw IllegalStateException("Missing local address")).port
    } finally {
        socket.close()
    }
}

/**
 * 尝试重新绑定端口，检查失败或关闭后是否释放监听资源。
 * @param port 客户端回调监听端口。
 */
func startupPortReleased(port: UInt16): Bool {
    // socket：当前连接或监听使用的 TCP 套接字。
    let socket = TcpServerSocket(bindAt: IPSocketAddress("127.0.0.1", port))
    try {
        socket.reuseAddress = false
        socket.bind()
        return true
    } catch (_: Exception) {
        return false
    } finally {
        socket.close()
    }
}

/**
 * 创建本地 h2c 模拟服务，测试结束后关闭并等待后台线程。
 * @param handler 按注册名称调用的业务函数或模拟请求回调。
 * @param action 本用例需要执行或验证拒绝行为的操作。
 */
func withStartupServer(handler: (HttpContext) -> Unit, action: (UInt16) -> Unit): Unit {
    // ready：当前步骤是否就绪或任务是否可立即执行。
    let ready = AtomicBool(false)
    // failed：模拟监听服务启动或运行失败的标记。
    let failed = AtomicBool(false)
    // quiet：关闭本地日志以减少测试输出的配置。
    let quiet = ClientConfig()
    quiet.localLogEnabled = false
    // server：接收回调的监听服务或本地模拟服务端。
    let server = ServerBuilder()
        .addr("127.0.0.1")
        .port(0)
        .logger(TransportLogBridge(ClientLogger(quiet)))
        .afterBind({=> ready.store(true)})
        .build()
    server.distributor.register(GRPC_METHOD, FuncHandler(handler))
    // worker：当前后台任务的执行句柄。
    let worker = spawn {
        try {
            server.serve()
        } catch (_: Exception) {
            failed.store(true)
        }
    }
    try {
        for (_ in 0..100) {
            if (ready.load() || failed.load()) {
                break
            }
            sleep(Duration.millisecond * 20)
        }
        if (!ready.load() || failed.load()) {
            throw IllegalStateException("Test server failed to bind")
        }
        action(server.port)
    } finally {
        server.close()
        worker.get()
    }
}

/**
 * 构造启动测试的合法 RPC 确认或应用拒绝响应。
 * @param ctx 当前 HTTP 请求回调或业务执行上下文。
 * @param rejected 是否让模拟服务端返回应用拒绝。
 */
func replyStartup(ctx: HttpContext, rejected!: Bool = false): Unit {
    // request：当前处理的调度或 RPC 请求。
    let request = decodeRequest(readRpcBody(ctx.request.body))
    // response：当前调用对应的 RPC 响应。
    let response = RpcResponse()
    response.reqId = request.reqId
    response.status = if (rejected) {
        0
    } else {
        1
    }
    response.data = if (rejected) {
        "false"
    } else {
        "true"
    }
    response.message = if (rejected) {
        "Rejected startup-test-token"
    } else {
        ""
    }
    ctx
        .responseBuilder
        .status(200)
        .header("content-type", "application/grpc")
        .header("trailer", "grpc-status")
        .body(grpcFrame(encodeResponse(response)))
        .trailer("grpc-status", "0")
}

/**
 * 生成仅连接本地模拟服务的启动测试配置。
 * @param serverPort 服务端明文 gRPC 端口。
 */
func startupTestConfig(serverPort: UInt16): ClientConfig {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = ClientConfig()
    config.serverPort = serverPort
    // callbackPort：当前测试为客户端预留的回调端口。
    var callbackPort = unusedStartupPort()
    while (callbackPort == serverPort) {
        callbackPort = unusedStartupPort()
    }
    config.port = callbackPort
    config.token = "startup-test-token"
    config.localLogEnabled = false
    config.remoteLogEnabled = false
    config.rpcTimeoutSeconds = 1
    config.startupRetryIntervalSeconds = 1
    config.shutdownGraceSeconds = 0
    return config
}

/**
 * 验证真实 h2c 连接下的启动重试、认证拒绝和资源释放。
 */
func startupConnectionChecks(): Unit {
    delayedStartupServerCheck()
    // heartbeats：模拟服务端收到的心跳累计次数。
    let heartbeats = AtomicInt64(0)
    // registrations：模拟服务端收到执行器注册的累计次数。
    let registrations = AtomicInt64(0)
    withStartupServer(
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                // request：当前处理的调度或 RPC 请求。
                let request = decodeRequest(readRpcBody(ctx.request.body))
                if (request.uri == "/beat") {
                    if (heartbeats.fetchAdd(1) < 2) {
                        ctx.responseBuilder.status(503).body("unavailable")
                        return
                    }
                } else {
                    registrations.fetchAdd(1)
                }
                // response：当前调用对应的 RPC 响应。
                let response = RpcResponse()
                response.reqId = request.reqId
                response.status = 1
                response.data = "true"
                ctx
                    .responseBuilder
                    .status(200)
                    .header("content-type", "application/grpc")
                    .header("trailer", "grpc-status")
                    .body(grpcFrame(encodeResponse(response)))
                    .trailer("grpc-status", "0")
        },
        {
            // port：客户端回调监听端口。
            port =>
                // config：客户端配置，构造客户端时复制为独立快照。
                let config = startupTestConfig(port)
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(config)
                client.register("startup", {_ => ExecuteResult.success()})
                try {
                    client.start()
                    check(heartbeats.load() == 3 && registrations.load() == 1,
                        "real h2c startup recovers after failed heartbeats")
                    check(rejects({=> client.start()}), "successful client cannot start twice")
                } finally {
                    client.close()
                }
                check(startupPortReleased(config.port), "successful startup closes its listener")
        }
    )

    heartbeats.store(0)
    registrations.store(0)
    withStartupServer(
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                // request：当前处理的调度或 RPC 请求。
                let request = decodeRequest(readRpcBody(ctx.request.body))
                if (request.uri == "/beat") {
                    heartbeats.fetchAdd(1)
                } else if (registrations.fetchAdd(1) == 0) {
                    ctx.responseBuilder.status(503).body("unavailable")
                    return
                }
                // response：当前调用对应的 RPC 响应。
                let response = RpcResponse()
                response.reqId = request.reqId
                response.status = 1
                response.data = "true"
                ctx
                    .responseBuilder
                    .status(200)
                    .header("content-type", "application/grpc")
                    .header("trailer", "grpc-status")
                    .body(grpcFrame(encodeResponse(response)))
                    .trailer("grpc-status", "0")
        },
        {
            // port：客户端回调监听端口。
            port =>
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(startupTestConfig(port))
                client.register("startup", {_ => ExecuteResult.success()})
                try {
                    client.start()
                    check(heartbeats.load() == 2 && registrations.load() == 2,
                        "registration failure retries the full startup pair")
                } finally {
                    client.close()
                }
        }
    )

    heartbeats.store(0)
    withStartupServer(
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                heartbeats.fetchAdd(1)
                ctx.responseBuilder.status(503).body("unavailable")
        },
        {
            // port：客户端回调监听端口。
            port =>
                // config：客户端配置，构造客户端时复制为独立快照。
                let config = startupTestConfig(port)
                config.startupMaxAttempts = 2
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(config)
                client.register("startup", {_ => ExecuteResult.success()})
                check(rejects({=> client.start()}) && heartbeats.load() == 2,
                    "real startup stops after configured attempts")
                client.close()
                check(startupPortReleased(config.port), "exhausted startup releases callback listener")
                check(rejects({=> client.start()}), "exhausted client instance cannot restart")
        }
    )

    heartbeats.store(0)
    withStartupServer(
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                heartbeats.fetchAdd(1)
                replyStartup(ctx, rejected: true)
        },
        {
            // port：客户端回调监听端口。
            port =>
                // config：客户端配置，构造客户端时复制为独立快照。
                let config = startupTestConfig(port)
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(config)
                client.register("startup", {_ => ExecuteResult.success()})
                try {
                    client.start()
                    check(false, "expected server rejection")
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
                    check(heartbeats.load() == 1 && !e.message.contains(config.token),
                        "server rejection fails immediately without leaking token")
                } finally {
                    client.close()
                }
                check(startupPortReleased(config.port), "rejected startup releases callback listener")
        }
    )

    heartbeats.store(0)
    withStartupServer(
        {
            // ctx：当前 HTTP 请求回调或业务执行上下文。
            ctx =>
                heartbeats.fetchAdd(1)
                ctx.responseBuilder.status(503).body("unavailable")
                ()
        },
        {
            // port：客户端回调监听端口。
            port =>
                // config：客户端配置，构造客户端时复制为独立快照。
                let config = startupTestConfig(port)
                config.startupMaxAttempts = 100
                config.startupRetryIntervalSeconds = 10
                config.localLogEnabled = true
                // waiting：启动流程是否进入重试等待阶段的测试标记。
                let waiting = AtomicBool(false)
                config.localLogSink = Some({
                    record => if (record.message.contains("retrying")) {
                        waiting.store(true)
                    }
                })
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(config)
                client.register("startup", {_ => ExecuteResult.success()})
                // startup：异步调用客户端启动方法的后台任务。
                let startup = spawn {
                    try {
                        client.start()
                        false
                    } catch (_: Exception) {
                        true
                    }
                }
                try {
                    for (_ in 0..150) {
                        if (waiting.load()) {
                            break
                        }
                        sleep(Duration.millisecond * 20)
                    }
                    check(waiting.load(), "client reaches cancellable startup retry interval")
                    // began：测试开始时刻，用于计算总耗时或关闭延迟。
                    let began = DateTime.now()
                    client.close()
                    check(startup.get() && DateTime.now() - began < Duration.second * 3,
                        "close cancels real startup without waiting full retry interval")
                    check(heartbeats.load() == 1 && startupPortReleased(config.port),
                        "cancelled startup sends no extra attempt and releases listener")
                } finally {
                    client.close()
                    startup.get()
                }
        }
    )

    withStartupServer(
        // 回调参数：ctx 为 当前 HTTP 请求回调或业务执行上下文。
        {ctx => replyStartup(ctx)},
        {
            // port：客户端回调监听端口。
            port =>
                // config：客户端配置，构造客户端时复制为独立快照。
                let config = startupTestConfig(port)
                config.port = port
                // client：SDK 客户端实例或复用的 HTTP/2 客户端。
                let client = SnailJobClient(config)
                client.register("startup", {_ => ExecuteResult.success()})
                // failure：本用例捕获的启动异常或异常说明。
                var failure = ""
                try {
                    client.start()
                } catch (e: Exception) {
                    // e：当前捕获的异常，记录前须经过脱敏。
                    failure = e.message
                }
                check(failure.contains("Client listener failed to start"),
                    "occupied listening port fails without registration retries: ${failure}")
                client.close()
        }
    )
}

/**
 * 先让服务端离线，再延迟启动，验证后续连接尝试可注册成功。
 */
func delayedStartupServerCheck(): Unit {
    // serverPort：服务端明文 gRPC 端口。
    let serverPort = unusedStartupPort()
    // waiting：启动流程是否进入重试等待阶段的测试标记。
    let waiting = AtomicBool(false)
    // ready：当前步骤是否就绪或任务是否可立即执行。
    let ready = AtomicBool(false)
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = startupTestConfig(serverPort)
    config.localLogEnabled = true
    config.localLogSink = Some({
        record => if (record.message.contains("retrying")) {
            waiting.store(true)
        }
    })
    // quiet：关闭本地日志以减少测试输出的配置。
    let quiet = ClientConfig()
    quiet.localLogEnabled = false
    // server：接收回调的监听服务或本地模拟服务端。
    let server = ServerBuilder()
        .addr("127.0.0.1")
        .port(serverPort)
        .logger(TransportLogBridge(ClientLogger(quiet)))
        .afterBind({=> ready.store(true)})
        .build()
    // 回调参数：ctx 为 当前 HTTP 请求回调或业务执行上下文。
    server.distributor.register(GRPC_METHOD, FuncHandler({ctx => replyStartup(ctx)}))
    // client：SDK 客户端实例或复用的 HTTP/2 客户端。
    let client = SnailJobClient(config)
    client.register("startup", {_ => ExecuteResult.success()})
    // serverWorker：模拟服务端监听循环的后台执行句柄。
    var serverWorker: ?Future<Unit> = None
    // startup：异步调用客户端启动方法的后台任务。
    let startup = spawn {
        try {
            client.start()
            true
        } catch (_: Exception) {
            false
        }
    }
    try {
        for (_ in 0..250) {
            if (waiting.load()) {
                break
            }
            sleep(Duration.millisecond * 20)
        }
        check(waiting.load(), "offline scheduler triggers startup connection retry")
        serverWorker = spawn {server.serve()}
        check(startup.get() && ready.load(), "client registers when initially offline scheduler comes online")
    } finally {
        client.close()
        server.close()
        serverWorker?.get()
        startup.get()
    }
    check(startupPortReleased(config.port), "delayed scheduler startup leaves callback port releasable")
}
