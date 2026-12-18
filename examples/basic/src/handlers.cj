package basic

import snailjob.{ExecuteResult, JobContext, SnailJobClient}
import stdx.encoding.json.{JsonNull, JsonObject, JsonString}

/**
 * 注册普通、失败、慢任务和日志示例执行器。
 * @param client 待注册示例执行器的 SDK 客户端。
 */
func registerExecutors(client: SnailJobClient): Unit {
    // 回调参数：context 为 本次执行独享的参数、日志和取消上下文。
    client.register("helloCangjie", {context => executeHello(context)})
    // 回调参数：context 为 本次执行独享的参数、日志和取消上下文。
    client.register("failCangjie", {context => executeFailure(context)})
    // 回调参数：context 为 本次执行独享的参数、日志和取消上下文。
    client.register("slowCangjie", {context => executeSlow(context)})
    // 回调参数：context 为 本次执行独享的参数、日志和取消上下文。
    client.register("logCangjie", {context => executeLogging(context)})
}

/**
 * 普通任务：读取身份、业务参数和分片信息，返回可序列化的执行结果。
 * @param context 本次执行独享的参数、日志和取消上下文。
 */
func executeHello(context: JobContext): ExecuteResult {
    context.checkCancellation()
    context.debug(
        "jobId=${context.jobId}, batchId=${context.taskBatchId}, taskId=${context.taskId}, retryCount=${context.retryCount}")

    // jobParams 来自管理页面，不是客户端环境变量。
    // 它可能是 JSON 对象、字符串、数组或 null，不应直接假设固定类型。
    // 如果管理页面填写的是 JSON 文本字符串，需要业务自行 fromStr 后校验字段。
    // params：业务参数转换为 JSON 对象后的值。
    if (let Some(params) <- (context.jobParams as JsonObject)) {
        // name：业务参数中 name 字段对应的 JSON 字符串。
        if (let Some(name) <- ((params.get("name") ?? JsonNull()) as JsonString)) {
            context.info("Hello, ${name.getValue()}")
        }
    }

    // 静态分片任务才使用这两个字段，索引从 0 开始。
    // 例如共 N 个分片时，可处理满足 recordId % N == shardingIndex 的记录。
    // 分片总数为 0 时不要执行取模运算。普通任务无需使用分片字段。
    if (context.shardingTotal > 0) {
        context.debug("shardingIndex=${context.shardingIndex}, shardingTotal=${context.shardingTotal}")
    }

    // 此处仅演示参数与日志。实际业务需设置数据库／HTTP 超时，并设计幂等键。
    // 日志会经过 SDK 脱敏；生产中应按需输出字段，避免记录完整业务敏感数据。
    context.info("Hello from Cangjie. params=${context.jobParams.toJsonString()}")
    context.checkCancellation()
    return ExecuteResult.success(message: "Cangjie task completed", result: context.jobParams)
}

/**
 * 业务校验不通过时可主动返回失败；服务端是否重试取决于任务配置。
 * @param context 本次执行独享的参数、日志和取消上下文。
 */
func executeFailure(context: JobContext): ExecuteResult {
    context.checkCancellation()
    return ExecuteResult.failure("Intentional failure for integration testing")
}

/**
 * 长任务：每个小步骤前检查取消，响应管理页面停止或执行超时。
 * @param context 本次执行独享的参数、日志和取消上下文。
 */
func executeSlow(context: JobContext): ExecuteResult {
    // 模拟 30 秒任务。实际业务按小批次处理，避免长时间阻塞在一个不可取消的调用中。
    // checkCancellation() 抛出的取消异常应交由 SDK 处理，不捕获后伪装成执行成功。
    for (_ in 0..300) {
        context.checkCancellation()
        sleep(Duration.millisecond * 100)
    }
    context.checkCancellation()
    return ExecuteResult.success()
}

/**
 * 日志：本地与远程分别按配置过滤；任务身份由 SDK 自动附加。
 * 演示各级别日志、显式位置及异常详情，错误日志不自动使任务失败。
 * @param context 本次执行独享的参数、日志和取消上下文。
 */
func executeLogging(context: JobContext): ExecuteResult {
    context.checkCancellation()
    // location 是业务显式提供的逻辑位置，不会自动获取源码行号。
    // 开启 config.logIncludeLocation = true 才会保留位置字段。
    context.trace("trace event", location: "logging-demo.cj:1")
    context.debug("debug event", location: "logging-demo.cj:2")
    context.info("info event", location: "logging-demo.cj:3")
    context.warn("warn event", location: "logging-demo.cj:4")
    context.error("error event", location: "logging-demo.cj:5", detail: "intentional logging test detail")
    // 输出 ERROR 日志不会自动改变任务结果，业务必须明确返回成功或失败。
    return ExecuteResult.success(message: "Logging test completed")
}
