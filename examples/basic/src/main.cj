package basic

import snailjob.{ClientConfig, ClientLogFormat, ClientLogLevel, SnailJobClient}
import std.collection.HashMap

/**
 * SnailJob 2.0.2 仓颉客户端接入示例。
 *
 * 启动前在 createConfig() 中设置 namespaceId、groupName、token。
 * 服务端默认 127.0.0.1:17888，客户端回调默认 127.0.0.1:17889。
 * 管理页面选择 Go 执行器，名称与 register() 的第一个参数一致。
 * 完整配置及调度步骤见 examples/basic/README.md。
 *
 * 创建并启动示例客户端，等待控制台输入后优雅关闭，失败时返回非零退出码。
 */
main(): Int64 {
    try {
        // config：客户端配置，构造客户端时复制为独立快照。
        let config = createConfig()
        // client：当前示例持有的 SDK 客户端实例。
        let client = SnailJobClient(config)

        // 执行器必须在 start() 之前注册；同一个名称不允许重复注册。
        // 处理函数可能并发执行，共享业务对象需要自行保证线程安全。
        registerExecutors(client)
        try {
            client.start()
            println(
                "Cangjie client started. Executor type: Go; executors: helloCangjie, failCangjie, slowCangjie, logCangjie")
            println("Press Enter to stop gracefully.")
            // 仅供交互式演示；常驻业务应接入宿主生命周期，避免长期阻塞控制台输入。
            readln()
        } finally {
            // 停止接收新任务，通知在途任务取消，在宽限时间内等待执行及补报。
            // 关闭应由应用生命周期统一管理，不要在任务处理函数中调用。
            client.close()
        }
        return 0
    } catch (e: Exception) {
        // e：当前捕获的异常，记录前须经过脱敏。
        // 不输出 config 或 Token。业务任务异常由 SDK 转换为失败结果；
        // 这里处理配置错误、启动失败等应用主流程异常。
        eprintln("Client failed: ${e.message}")
        return 1
    }
}

/**
 * 所有配置均直接在代码中设置，SDK 和 Demo 不读取部署环境变量。
 * 修改后重新编译并重启；构造客户端时会校验并复制配置。
 */
func createConfig(): ClientConfig {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = ClientConfig()

    // 服务端 gRPC 地址，端口范围 1..65535；不是管理页面端口。
    config.serverHost = "127.0.0.1"
    config.serverPort = 17888
    // 本机监听地址。跨机器部署可监听 0.0.0.0，advertiseHost 填服务端可达的真实地址。
    config.bindHost = "127.0.0.1"
    config.advertiseHost = "127.0.0.1"
    config.port = 17889

    // 设置服务端对应的命名空间与分组，以下为通用占位值。
    config.namespaceId = "your_namespace"
    config.groupName = "your_group"
    // 替换为该分组实际 Token。以下仅为占位值，不要提交实际凭据。
    config.token = "REPLACE_WITH_GROUP_TOKEN"

    // 心跳间隔默认 10 秒，允许 1..15 秒。
    config.heartbeatSeconds = 10
    // 单次 RPC／握手超时，至少 1 秒；业务执行超时在服务端任务配置中设置。
    config.rpcTimeoutSeconds = 5
    // 首次心跳和执行器注册最多尝试 3 次（包含首次），允许 1..100；1 表示不重试。
    config.startupMaxAttempts = 3
    // 启动通信失败后的固定重试间隔，允许 1..300 秒；关闭时可中断等待。
    config.startupRetryIntervalSeconds = 2
    // 当前实例同时执行的业务函数数量，至少 1。
    config.maxConcurrentTasks = 8
    // 同一 jobId 最多并发 4 个业务函数；超过部分在预算内排队。
    config.maxConcurrentPerJob = 4
    // 批次并发还受服务端 parallelNum 限制，实际取各级上限的较小值。
    config.maxConcurrentPerBatch = 4
    // 全局／单任务等待队列上限；0 表示不允许等待，但仍允许立即执行。
    config.maxQueuedTasks = 1024
    config.maxQueuedTasksPerJob = 128
    // 运行、等待、待补报和去重记录的总容量。按频率和保留时间估算，满时拒绝新调度。
    config.maxRetainedTasks = 4096
    // 任务终态后的保留阈值，至少 1 秒；结果确认且函数退出后才能清理。
    config.resultRetentionSeconds = 3600
    // 关闭时等待执行及补报的宽限时间，允许 0；不会强制杀死业务线程。
    config.shutdownGraceSeconds = 10
    // 空字符串保持内存模式；启用时填写实例独占、重启后保留的本地数据目录。
    // 目录须支持硬链接，保存任务参数和结果明文，需由部署环境限制访问权限。
    config.resultStoreDirectory = ""
    // config.resultStoreDirectory = "/data/example-app/snailjob-results"
    // 已提交记录与在途最大结果预留的总预算，允许 8 MiB..1 TiB，默认 256 MiB。
    // 写入失败后拒绝新任务并重试；只恢复已提交终态，不恢复未完成业务或日志。
    config.maxResultStoreBytes = 256 * 1024 * 1024

    // SDK 默认无自定义标签。这里显式配置为空字典，需要路由标签时按下面示例添加。
    config.labels = HashMap<String, String>()
    // config.labels["env"] = "dev"
    // config.labels["app"] = "example-app"
    // 最多 30 项；键长 1..64，允许 ASCII 字母、数字、下划线、点和连字符。
    // 值不能包含控制字符；合并自动标签后的 JSON 不超过 512 UTF-8 字节。
    // 自动标签 state=up、source=cj 不能覆盖成其他值。

    // 本地与远程日志独立开关、独立最低级别。
    config.localLogEnabled = true
    config.remoteLogEnabled = true
    // 可选 ClientLogLevel.Trace/Debug/Info/Warn/Error/Off，默认 Info。
    config.localLogLevel = ClientLogLevel.Info
    config.remoteLogLevel = ClientLogLevel.Info
    // 默认 Text，可选 ClientLogFormat.Json。
    config.logFormat = ClientLogFormat.Text
    // 保留业务显式提供的 location；不会自动获取源码行号。
    config.logIncludeLocation = false
    // 额外脱敏值，最多 32 项，每项 1..4096 UTF-8 字节；Token 始终自动脱敏。
    config.logRedactedValues = Array<String>()
    // config.logRedactedValues = ["需要脱敏的业务敏感值"]
    // 对日志消息、位置、详情等字段分别脱敏并截断，允许 128..16384 字节。
    config.maxLogMessageBytes = 16384
    // 远程日志缓冲：至少 1 条，编码字节预算允许 1024..67108864 字节。
    // 任一预算耗尽就丢弃新增日志并报告计数；队列不落盘。
    config.maxBufferedLogs = 1024
    config.maxBufferedLogBytes = 8 * 1024 * 1024
    // None 表示按 logFormat 写标准错误流；自定义回调会替代默认控制台输出。
    config.localLogSink = None
    // config.localLogSink = Some({ record => eprintln(record.toJsonString()) })
    // 回调收到已过滤、脱敏、截断的记录，须线程安全、快速返回，不得重入 SDK 日志／关闭。
    // 文件轮转及外部日志系统的关闭由业务负责。

    // 监控采样间隔 1..60 秒；同一告警码的最小发送间隔至少 1 秒。
    config.monitoringIntervalSeconds = 1
    config.alertIntervalSeconds = 30
    // 待确认结果达到数量阈值，或最老结果达到秒数阈值时告警。
    config.resultBacklogAlertThreshold = 32
    config.resultBacklogAlertSeconds = 30
    // 快照可导出 JSON 或 Prometheus 文本，由业务自己的监控端点／采集器发布。
    config.metricsSink = None
    // config.metricsSink = Some({ snapshot => eprintln(snapshot.toPrometheus()) })
    // 告警含固定 code/message 和指标快照；默认按本地日志级别输出 WARN。
    config.alertSink = None
    // config.alertSink = Some({ alert => eprintln(alert.toJsonString()) })
    // 两种监控回调在独立监控线程顺序调用，须快速返回，不可调用 SDK start()/close()。

    config.validate()
    return config
}
