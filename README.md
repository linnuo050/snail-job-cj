# snail-job-cj

## 简介

`snail-job-cj` 是 SnailJob 的原生仓颉任务调度客户端，SDK 版本为 **0.1.0**，以 **SnailJob 2.0.2** 为协议基准。业务任务直接在仓颉进程中执行，无需 JVM、Go 或 Python 运行时。

客户端沿用现有 Java 服务端和管理前端：任务调度、CRON、重试策略由服务端负责，客户端负责注册、接收任务、执行业务、回传结果和日志。目前通过 **Go 执行器类型（3）** 接入，客户端实例标识以 `cj-` 开头。

支持集群、广播和静态分片任务，适用于定时调用已注册的仓颉处理函数。工作流、Map、MapReduce 等能力不在当前版本支持范围内。核心源码使用仓颉通用 API，按目标平台重新构建；平台配置与验证范围见下文。

## 功能说明

### 已实现

| 能力 | 说明 |
|---|---|
| 注册与心跳 | 启动通信失败时按配置重试，周期心跳、执行器同步及连接恢复后的重新注册 |
| 基础任务 | 集群、广播、静态分片；通过任务上下文获取分片索引和总数 |
| 业务参数与结果 | JSON／文本参数、64 位任务 ID、成功／失败结果回传 |
| 执行控制 | 实例／任务／批次并发上限、有界排队、排队取消与超时、保留记录内去重及业务异常转失败 |
| 结果补报 | 内存退避重试；可选本地结果持久化，进程重启后补报终态结果并恢复保留期内去重记录 |
| 停止与超时 | 服务端停止、任务超时、客户端关闭时发出协作式取消信号 |
| 连接复用 | 心跳／注册与结果／日志分别复用控制、数据通道；故障重连及握手／RPC 超时 |
| 标签路由 | 自定义标签、字段限制校验和必要标签合并 |
| 任务日志 | 本地／远程独立开关和级别、TEXT／JSON、显式位置和详情 |
| 日志保护 | Token 及自定义值脱敏、字段截断、远程队列条数／字节上限 |
| 日志扩展 | 自定义本地日志回调，可对接业务日志系统 |
| 运行监控 | 任务与上报计数、执行／队列／积压快照、JSON／Prometheus 文本导出、合并限频告警回调 |
| 应用生命周期 | 健康／就绪快照、暂停与恢复接收、等待已接收任务及结果排空；关闭时协作取消并回收资源 |

### 未支持

| 能力 | 当前状态 |
|---|---|
| DAG 工作流、工作流上下文 | 未实现；工作流调度明确拒绝 |
| Map 动态拆分、MapReduce | 未实现；对应任务类型明确拒绝 |
| 分布式业务重试模块 | 未实现；普通任务的服务端失败重试可用 |
| 内置 HTTP／Shell／CMD／PowerShell 执行器 | 未实现；可在自定义函数中调用业务服务 |
| 配置热更新、运行中修改标签、服务端路由摘除接口 | 未实现；本地暂停接收已支持 |
| 任务管理 OpenAPI SDK | 未实现；任务通过现有管理页面配置 |
| 日志持久化、未完成任务恢复 | 未实现；结果持久化只恢复已提交的终态记录，不恢复排队或执行中的业务 |
| TLS／mTLS、压缩消息、流式 RPC | 未实现，当前仅使用明文 h2c unary gRPC |
| 内置日志文件轮转、自动调用位置 | 未实现；文件轮转由外部日志系统负责，位置由业务显式传入 |

## 相关链接

- [仓颉 SDK 源码](https://github.com/linnuo050/snail-job-cj)
- [SnailJob Java 服务端](https://gitee.com/aizuda/snail-job)
- [SnailJob 管理前端](https://gitee.com/opensnail/snail-job-admin)
- [Go 客户端](https://gitee.com/opensnail/snail-job-go)
- [Python 客户端](https://gitee.com/opensnail/snail-job-python)
- [完整配置与 Demo 说明](examples/basic/README.md)
- [测试说明](tests/README.md)、[依赖与来源](THIRD_PARTY_NOTICES.md)

## 环境要求

开发环境需提供 Git、仓颉工具链中的 `cjc`、`cjpm`，以及与目标平台匹配的 stdx。当前版本已在 Cangjie 1.0.6、stdx 1.0.5.1 上完成验证，服务端协议基准为 SnailJob 2.0.2。

### 平台与构建边界

仓颉支持源码跨平台，但原生编译产物与 stdx 二进制库仍与操作系统、CPU 架构及工具链版本相关。SDK 不直接调用 Windows API，也不按操作系统维护不同的任务执行实现；部署到另一个目标时，使用对应工具链和依赖重新构建。

| 目标 | CJPM target | 当前验证范围 |
|---|---|---|
| Windows x64 | `x86_64-w64-mingw32` | 已完成 SDK／Demo 编译、原生测试及真实服务端联调 |
| Linux x64 | `x86_64-unknown-linux-gnu` | 已提供依赖声明，尚未在目标系统完成编译及运行验收 |
| Linux ARM64 | `aarch64-unknown-linux-gnu` | 已提供依赖声明，尚未在目标系统完成编译及运行验收 |

其他目标需先确认相应仓颉和 stdx 发行支持，并按 `cjc -v` 显示的 target 添加二进制依赖声明，完成目标环境验收。

SDK／Demo 使用标准 `cjpm build` 构建，测试通过 `tests/runner` 运行。stdx 按目标平台在 `target.*.bin-dependencies` 中声明，编译依赖和动态库搜索路径由开发及部署环境配置。

### stdx 环境

`CANGJIE_STDX_PATH` 指向当前编译目标的 stdx 原生库目录，其中包含 `.cjo` 及配套库文件。该目录不得混放不同系统或架构的产物。

| 运行环境 | stdx 原生动态库 | 运行时搜索路径 |
|---|---|---|
| Windows | DLL | `PATH` |
| Linux | `.so` | `LD_LIBRARY_PATH`，或系统动态链接器的标准配置 |

先按对应发行包说明初始化仓颉环境，再配置 stdx；无需向业务工程复制编译器或其他语言运行时。已经生成的 Windows 原生产物不能直接当成 Linux 库使用。

所有客户端参数通过 `ClientConfig()` 在代码中配置，SDK 和 Demo 不读取客户端配置环境变量。以上环境变量只参与开发工具链、编译依赖和原生库定位。

## 开始使用

### 1. 准备服务端

启动 SnailJob 2.0.2 服务端和现有管理前端，创建命名空间与分组，并取得对应分组 Token。

服务端默认 gRPC 端口为 `17888`。客户端连接使用 gRPC 端口，管理页面端口用于访问控制台。命名空间、分组和 Token 必须与服务端配置一致。

客户端通信使用明文 HTTP/2（h2c）承载 unary gRPC。管理页面使用 HTTPS 不影响独立的明文 gRPC 端口；若客户端连接的 gRPC 端口启用了 TLS，则当前版本无法连接。`serverHost` 填写主机名或 IP，不包含 `http://` 或 `https://` 前缀。

### 2. 在第三方应用中添加依赖

在业务工程 `cjpm.toml` 中添加以下 Git 源码依赖：

```toml
[dependencies]
snailjob = { git = "https://github.com/linnuo050/snail-job-cj.git" }
```

首次使用时执行 `cjpm update` 获取 SDK，实际提交由 `cjpm.lock` 锁定。将锁文件纳入业务工程版本控制，后续执行 `cjpm build` 使用锁定提交；需要升级依赖时再执行 `cjpm update`。

业务源码仅直接导入 `snailjob` 时，无需在业务清单中重复 SDK 的平台依赖声明。业务源码若直接导入 `stdx.encoding.json` 等 stdx 包，也需在业务工程声明相应 target 的二进制依赖；可参考 [Demo 清单](examples/basic/cjpm.toml) 中的 Windows／Linux 配置。`CANGJIE_STDX_PATH` 及动态库搜索路径仍需在开发、部署环境中配置。

导入的仓颉包名为 `snailjob`。`vendor/h2c` 是 SDK 必需的传递依赖，无需业务应用再次声明；分发 SDK 源码时须保留该目录及许可证。

### 3. 配置客户端并注册执行器

下面是可放入业务项目 `src/main.cj` 的最小示例，包名按自己的项目调整：

```cangjie
package myapp

import snailjob.{ClientConfig, ExecuteResult, SnailJobClient}

main(): Int64 {
    // 在构造客户端前设置连接身份、监听地址及运行参数。
    let config = ClientConfig()
    config.serverHost = "127.0.0.1"
    config.serverPort = 17888
    config.namespaceId = "your_namespace"
    config.groupName = "your_group"
    config.token = "替换为实际分组Token"

    config.bindHost = "127.0.0.1"
    config.advertiseHost = "127.0.0.1"
    config.port = 17889
    config.maxConcurrentTasks = 8

    // 应用持有客户端实例，启动前注册业务处理函数。
    let client = SnailJobClient(config)
    // context 是本次执行独享的上下文，包含业务参数和取消信号。
    client.register("syncOrder", { context =>
        context.checkCancellation()
        context.info("开始同步订单")
        // 在这里调用仓颉业务，context.jobParams 是服务端下发的任务参数。
        ExecuteResult.success(message: "订单同步完成", result: context.jobParams)
    })
    try {
        client.start()
        readln()
    } finally {
        client.close()
    }
    return 0
}
```

`config.token` 使用分组认证 Token。业务应用可从自身配置层取得凭据后赋值，实际凭据不应提交至源码仓库。

一个应用通常持有一个客户端实例，在应用启动时注册并启动，在应用关闭时调用 `close()`。同一处理函数可能并发执行，共享业务对象须满足线程安全要求。

`start()` 同步完成回调端口绑定、可选结果存储校验与恢复、首次心跳和执行器注册。启动通信失败时默认最多尝试 3 次（包含首次），每次失败后间隔 2 秒；成功后返回，耗尽次数后抛出异常并关闭启动资源。

```cangjie
config.startupMaxAttempts = 3           // 1..100，设置为 1 可禁用重试
config.startupRetryIntervalSeconds = 2  // 1..300 秒，固定间隔
```

上述配置须在构造客户端之前设置。每次重试重新执行心跳和执行器注册，不执行或重放业务任务；回调监听端口只绑定一次，启动完成前拒绝业务调度。配置校验错误、回调端口监听失败、结果存储初始化或恢复失败、服务端应用级拒绝，以及 HTTP 401/403、gRPC PERMISSION_DENIED/UNAUTHENTICATED 均不进入启动通信重试。启动期调用 `close()` 会取消重试，重试等待可被中断，已开始的 RPC 仍受通信超时约束。

单个 RPC 的 `rpcTimeoutSeconds` 与尝试次数、间隔分别生效，没有单独的启动总超时配置。失败或关闭后的实例不可再次启动，需新建实例；启动成功后继续使用周期心跳和连接恢复机制。

`readln()` 仅供交互式控制台示例等待退出。常驻服务应接入应用生命周期，由退出处理调用 `close()`；强制终止或进程崩溃不会执行该关闭流程。

### 4. 编译并启动

在第三方业务项目根目录执行：

```shell
cjpm update
cjpm build
cjpm run
```

如需直接运行本项目 Demo，先在 [createConfig()](examples/basic/src/main.cj) 中设置命名空间、分组和 Token，再从 SDK 根目录执行：

```shell
cd examples/basic
cjpm update
cjpm run
```

Demo 使用 GitHub 上的 SDK 依赖，按 Enter 优雅退出。验证本地 SDK 源码使用 [原生测试入口](tests/README.md)。完整配置及任务操作见 [Demo 说明](examples/basic/README.md)。

### 5. 在管理页面创建任务

1. 进入与客户端一致的命名空间、分组，确认在线机器中出现 `cj-` 节点。
2. 新增定时任务，执行器类型选择 **Go**。
3. 业务示例的执行器名称填 **syncOrder**；运行项目 Demo 时填 **helloCangjie**。
4. 任务类型选择集群，设置 CRON 或固定间隔，配置业务参数及执行超时后保存。
5. 手动执行或等待调度，查看任务批次、执行结果和远程日志。

跨机器部署时，将 `bindHost` 设为本机监听地址（例如 `0.0.0.0`），`advertiseHost` 设为服务端可达的真实客户端地址，并开放 `port`。同机多个实例使用不同回调端口。

## 使用示例

以下代码在任务处理函数中使用。完整可运行示例见 [handlers.cj](examples/basic/src/handlers.cj)。

### 参数与返回结果

```cangjie
context.debug("jobId=${context.jobId}, taskId=${context.taskId}")
// 参数是 JsonValue，可根据业务协议检查对象、字符串、数组等具体类型。
ExecuteResult.success(message: "执行完成", result: context.jobParams)
// 业务校验失败时使用 ExecuteResult.failure("业务失败原因")。
```

### 静态分片

```cangjie
if (context.shardingTotal > 0) {
    context.info("当前分片 ${context.shardingIndex}，总分片 ${context.shardingTotal}")
    // 分片索引从 0 开始，业务自行按分片处理数据，例如 recordId % N == index。
}
```

### 响应停止与超时

```cangjie
for (_ in 0..100) {
    context.checkCancellation()
    // 按小批次执行业务，并给数据库、HTTP 等阻塞调用设置超时。
}
```

取消是协作式的，不会强制杀死线程。不要吞掉取消异常后返回成功；不配合取消的函数会继续占用并发槽位直到退出。

### 标签与日志配置

构造客户端之前设置：

```cangjie
config.labels["env"] = "prod"
config.labels["app"] = "example-app"
config.localLogLevel = ClientLogLevel.Warn
config.remoteLogLevel = ClientLogLevel.Info
config.logFormat = ClientLogFormat.Json
config.logIncludeLocation = true
// 可选：替代默认控制台输出，对接业务自己的日志系统。
// config.localLogSink = Some({ record => eprintln(record.toJsonString()) })
```

任务中可调用 `context.trace/debug/info/warn/error`。位置和异常详情由业务显式提供；输出 ERROR 日志不会自动使任务失败。

同一分组内的实例应提供兼容的执行器集合。不同应用共用分组时，应在客户端和服务端任务中配置匹配的应用标签；仅注册不同执行器名称不能代替路由隔离，未配置目标标签的任务仍可能下发到其他同组实例，客户端会拒绝未注册的执行器。

标签最多 30 个自定义条目，合并后的 JSON 不超过 512 UTF-8 字节；`state=up`、`source=cj` 为保留标签。日志默认缓冲上限为 1024 条、8 MiB，任一预算耗尽时丢弃新增日志并报告计数。完整 40 项配置及取值限制见 [配置说明](examples/basic/README.md#全部可配置项)。

## 并发与运行监控

```cangjie
config.maxConcurrentTasks = 16
config.maxConcurrentPerJob = 4
config.maxConcurrentPerBatch = 4
config.maxQueuedTasks = 256
config.maxQueuedTasksPerJob = 64
config.resultBacklogAlertThreshold = 32
config.resultBacklogAlertSeconds = 30
config.metricsSink = Some({ snapshot =>
    // 将 snapshot.toPrometheus() 或 snapshot.toJsonString() 交给业务监控系统。
    eprintln(snapshot.toJsonString())
})
config.alertSink = Some({ alert => eprintln(alert.toJsonString()) })
```

配置须在构造客户端前完成。`client.metrics()` 提供按需采样，周期回调在启动成功后运行，默认每秒执行。启动失败由 `start()` 异常通知应用。指标覆盖接收／拒绝／重复请求、成功／失败／停止、运行／排队／保留任务、待补报数量与年龄、日志缓冲与丢弃、上报失败、心跳失败、TCP 建连与重连及回调异常。

`acceptedTasks` 表示接收成功，`succeededTasks` 表示成功终态，不等于服务端已确认；确认积压以 `pendingResults` 为准。停止计数也不代表业务函数已经退出，可结合 `activeTasks` 观察实际占用。指标按客户端实例聚合，不自动按 jobId 或批次生成标签。Prometheus 文本不附带动态标签，多客户端采集时由应用区分实例。

告警码包括 `task_rejected`、`result_backlog`、`result_report_failed`、`log_report_failed`、`remote_logs_dropped`、`heartbeat_failed`、`metrics_sink_failed`、`shutdown_unreported`、`result_store_failed`。相同码合并并按 `alertIntervalSeconds` 限频，默认写本地 WARN；应用可通过回调接入外部平台。快照与告警不包含任务参数或认证信息，不保证持久投递。回调须快速返回，不得调用客户端启停方法；SDK 不内置监控 HTTP 端口或外部通知服务。

## 测试代码

`tests/` 验证本地 SDK 源码的协议、调度、监控、持久化和 h2c 通信，包含并发负载、模拟服务端重启、结果恢复、存储故障及暂停排空。执行方法、负载参数及覆盖范围见 [测试说明](tests/README.md)。

## 业务使用要求与限制

### 重复执行与状态恢复

默认 `resultStoreDirectory = ""`，结果与去重记录仅保存在内存中。启用持久化后，已提交的终态结果在进程重启时恢复；未确认结果继续补报，保留期内已确认结果用于去重，不重新调用处理函数。排队中、执行中，以及尚未成功提交结果文件的任务不在恢复范围内。业务副作用与本地结果文件没有跨系统事务，业务仍须使用唯一键、事务或幂等表处理重复执行。远程日志始终使用内存缓冲。

调度去重以批次 ID、任务 ID、重试次数和重试场景识别，仅在对应记录仍被保留时有效。服务端合法重试可形成新的执行，不属于重复请求。`resultRetentionSeconds` 从任务进入终态时计算；只有结果已确认且业务函数已退出的记录才会被清理。它不保证结果确认后再保留完整的配置时长。

### 结果持久化配置与部署

在构造客户端前显式启用，目录由部署环境提供并在重启后保留：

```cangjie
config.resultStoreDirectory = "/data/example-app/snailjob-results"
config.maxResultStoreBytes = 256 * 1024 * 1024
```

目录必须是单实例独占的本机专用目录，并支持同目录硬链接原子发布。Windows 可使用 NTFS 上的业务数据目录；其他目标须验证对应文件系统及仓颉标准库实现。不支持网络文件系统、跨主机共享卷或跨进程命名空间共享。结果以版本头、校验和、不可覆盖文件及独立确认标记保存；校验和用于检测非恶意损坏。启动时拒绝损坏记录、未知文件、身份不匹配和超出预算的数据。请停止实例并备份后人工处理，勿删除未确认结果来恢复就绪。

存储绑定服务端地址、命名空间、分组、监听与回调地址及端口，同时保存稳定的 `cj-` 实例标识；重启须沿用这些配置。认证配置不作为目录身份或进程占用元数据保存，Token 轮换不改变目录身份；任务参数与业务结果仍会原样持久化。更换绑定配置应先排空并使用新目录，或安排有审核的迁移；不要把原目录直接交给另一个实例。

文件包含任务参数和结果明文，应限制目录访问权限并纳入数据保留策略。`maxResultStoreBytes` 默认 256 MiB，允许 8 MiB..1 TiB；启用时 `maxRetainedTasks` 不得超过 1,000,000。接收任务前按原始请求和最大结果大小预留空间，因此磁盘预算可能先于内存队列预算耗尽；容量不足时拒绝新任务，不提前淘汰去重记录。这是结果记录与预留的逻辑预算，不是目录的物理磁盘配额；身份文件、占用文件、临时文件及文件系统开销需额外预留空间。建议使用部署环境提供的绝对目录，避免工作目录变化导致误用新目录。

任务进入终态后尝试落盘，补报前再次保证结果已提交；写入失败时保留内存结果、标记存储不健康、拒绝新调度并后台重试。服务端明确确认后再写本地确认标记；确认丢失或标记失败可能重复上报同一结果，提供至少一次补报语义。目录使用进程占用记录防止旧写入者尚存活时被接管。

持久化保障范围为已提交终态在进程异常退出后的恢复；不承诺断电、内核崩溃或存储介质故障时的持久性，也不提供业务恰好一次执行保证。

### 健康、暂停与排空

```cangjie
// 可接入宿主的存活／就绪 HTTP 探针，不额外开放 SDK 监听端口。
let health = client.health()
eprintln(health.toJsonString())

client.pause()                           // 停止接受新任务，已接收的排队及运行任务继续
let drained = client.drain(timeoutSeconds: 30) // 自动暂停，等待任务、结果确认及远程日志排空
if (drained) {
    client.close()                      // 计划退出
} else {
    client.resume()                     // 业务决定继续服务，或保持暂停处理积压
}
```

`ClientState` 为 `Created/Starting/Running/Paused/Closing/Closed/Failed`，JSON 使用小写名称。`isLive` 表示启动中或回调监听仍存活的运行／暂停实例；`isReady` 还要求未暂停、注册通信健康、存储健康且具备基本容量。就绪表示客户端本地接收条件成立，不代表服务端异步节点／标签缓存已传播完成，也不保证某个具体 jobId 一定具备名额。`reason` 为生命周期名称或 `ready`、`listener_unavailable`、`registration_unavailable`、`result_store_unavailable`、`capacity_exhausted`。

`controlPlaneHealthy` 根据最近一次完整心跳／执行器同步及新鲜度判断；通信失败被检测后失去就绪，监听存活时保持存活状态，后续心跳恢复后重新判断。健康查询本身不发送探测 RPC，也不读写结果目录。`resultStoreHealthy` 表示未启用持久化，或存储已打开且没有尚未恢复的已检测文件操作故障；它不代表持续磁盘可写性探测。`pendingPersistence` 是内存已有终态但尚未成功提交文件的数量，`recoveredResults` 包含本次恢复的未确认及保留期内已确认结果；累计执行计数在重启时重新计数。

`pause()`／`resume()` 可重复调用，只适用于运行或暂停状态。暂停是本地接收门禁，不会从服务端路由中摘除；新调度明确拒绝，后续处理由服务端失败／重试策略决定。已知的相同重复请求仍按去重记录响应。网络恢复不会自动解除人工暂停。

`drain(timeoutSeconds: 30)` 先暂停，再等待业务函数退出、队列、待确认结果、待持久化结果和远程日志全部清空。允许 0..86400 秒，0 只检查当前快照；超时返回 `false` 并保持暂停，并发 `resume()` 或关闭也会中断等待。排空不会取消已接收任务；`close()` 仍沿用协作取消及关闭宽限期语义。生命周期操作由应用主流程协调，不要在任务处理函数或 SDK 回调中调用排空、启停方法。

`isDrained` 只表示采样时运行、排队、待确认／待持久化结果和远程日志缓冲均为空，不表示客户端已关闭，也不保证所有日志可靠送达；日志仍受丢弃策略和内存缓冲限制。

`health()` 和 `metrics()` 可在启动前及关闭后调用，为跨组件近似快照，不是事务账本。正常关闭后为 `Closed`，此前发生致命故障或关闭失败时可保留 `Failed`。关闭未启动实例也会进入不可再次启动的终态；启动失败后的实例须重新构造。

### 容量与取消

达到实例、任务或批次并发上限时，在 `maxQueuedTasks` 和 `maxQueuedTasksPerJob` 预算内排队；队列或 `maxRetainedTasks` 记录容量满时拒绝新调度。等待队列选择到达较早且具备名额的任务，受限批次不阻塞其他可执行任务。任务从接收时计算超时，排队时间也占用执行期限。

记录容量包含运行中、等待中、待补报和未过期终态记录。应按“持续接收频率 × 保留时长”，加上在途及故障积压估算容量，不能只按瞬时并发数估算。默认 4096 条、3600 秒并不适用于持续高频下发。容量不足时不会提前淘汰已确认的去重记录，应调整参数和业务幂等方案。

超时和停止可先回传停止状态，业务函数仍需检查取消信号才能结束。数据库、HTTP 等阻塞调用应设置超时；忽略取消的函数可能继续产生副作用，并占用并发槽位。`shutdownGraceSeconds` 控制关闭时的排空等待窗口，后续连接关闭、后台 RPC 和监控回调结束仍可能耗时，不是进程退出总时长的硬上限。

### 传输与日志

- h2c 不提供传输加密。Token 认证不等于加密，任务参数、结果、日志及认证信息均按明文传输；需要 TLS／mTLS 的部署无法直接使用当前客户端。
- 结果补报只重试上报，不重新执行业务；日志确认丢失时可能重复上传。日志缓冲满时会丢弃新增日志，不能作为可靠审计存储。
- 单条 gRPC 消息上限为 4 MiB，执行结果 JSON 超过 2 MiB 时转为失败；日志文本字段默认上限为 16 KiB。
- Token 和显式配置的敏感值按字面匹配脱敏，不会自动识别全部业务敏感信息；业务日志应选择必要字段。

### 上线验收

上线前应在实际部署环境验证依赖加载、预期并发与频率、重复下发、服务端重启、断网、进程退出、超时、告警及补偿，并按业务要求进行持续运行和滚动升级验收。平台验证范围见 [环境要求](#环境要求)。

## 项目结构

```text
src/                 客户端、调度运行时、监控、日志、协议与传输源码
vendor/h2c/          必需的 HTTP/2 传输依赖及许可证
examples/basic/      全量配置和基本任务示例
protocol/            SnailJob protobuf 协议定义
tests/               仓颉原生测试及标准工具链测试入口
```

内部代码按职责划分，公共导入包保持为 `snailjob`：

| 文件 | 职责 |
|---|---|
| `snail_job_client.cj` | 公共 API、RPC 入口、启动关闭和控制面心跳 |
| `runtime.cj` | 任务接收、执行、停止超时、状态保留和后台任务协调 |
| `scheduler.cj` | 实例／任务／批次名额及有界等待队列 |
| `task_state.cj` | 单次执行状态和结果投递状态同步 |
| `result_reporter.cj` | 持久化前置校验、结果确认与退避补报 |
| `result_store.cj`、`result_store_lease.cj` | 结果目录身份、单写者占用、容量预留、记录与确认文件管理 |
| `stored_result.cj`、`result_store_codec.cj`、`persistence_constants.cj` | 终态恢复校验、版本及完整性编解码、持久化边界常量 |
| `client_state.cj`、`client_health.cj`、`client_lifecycle.cj` | 公共生命周期与健康快照、内部通信和就绪门禁 |
| `remote_logs.cj` | 日志缓冲预算、批量投递与失败保留 |
| `metrics.cj`、`telemetry.cj` | 不可变指标、导出、告警合并限频和回调隔离 |
| `model.cj`、`client_config.cj` | 业务上下文、协议请求模型及配置 |
| `logging.cj`、`startup.cj` | 本地日志适配和启动重试 |
| `constants.cj`、`wire_constants.cj` | 包内协议状态、运行预算、配置边界及 protobuf wire 常量 |
| `protocol.cj`、`json.cj`、`transport.cj` | 编解码、JSON 辅助和连接复用 |

编译与测试使用开发环境中的仓颉工具链。构建输出位于 `target/`；源码依赖包含 `src/`、`vendor/h2c/` 及相应包配置和许可证。协议与依赖来源见 [第三方说明](THIRD_PARTY_NOTICES.md)。

## 版权

项目采用 [Apache License 2.0](LICENSE)。第三方 HTTP/2 传输代码保留原版权、许可证和修改说明，详见 [第三方说明](THIRD_PARTY_NOTICES.md) 与 [传输来源](vendor/h2c/UPSTREAM.md)。