# 基本任务 Demo

此示例连接 SnailJob 2.0.2 服务端，展示配置、执行器注册、参数读取、结果返回、日志、协作取消和优雅退出。启动及配置入口为 [src/main.cj](src/main.cj)，任务处理函数位于 [src/handlers.cj](src/handlers.cj)。工具链、stdx 及平台要求见 [环境要求](../../README.md#环境要求)。

## 代码结构

1. `createConfig()`：在代码中显式设置全部 40 项配置，注释给出用途和取值限制。
2. `registerExecutors()`：启动前注册四个具名处理函数。
3. `executeHello()`：读取任务身份、参数、重试次数和静态分片信息，返回原始参数作为结果。
4. `executeFailure()`：明确返回业务失败。
5. `executeSlow()`：长任务周期性检查取消或超时。
6. `executeLogging()`：输出不同级别日志及显式位置、详情。
7. `main()`：启动、等待退出、在 finally 中关闭客户端。

## SDK 依赖

Demo 使用 GitHub 仓库中的 SDK，在 `cjpm.toml` 中声明：

```toml
[dependencies]
snailjob = { git = "https://github.com/linnuo050/snail-job-cj.git" }
```

首次使用或主动更新 SDK 时运行 `cjpm update`，实际提交记录在 `cjpm.lock` 中；后续构建使用锁定提交。示例使用的配置和 API 必须包含在该提交中。`vendor/h2c` 随 SDK 自动获取，无需单独声明。

Demo 编译的是锁定的 GitHub SDK 提交；修改项目根目录下的 `src/` 不会自动改变 Demo 使用的版本。本地 SDK 源码的验证方式见 [测试说明](../../tests/README.md)。

## 编译与启动

先修改 `src/main.cj` 的 `createConfig()`，设置匹配服务端的 `namespaceId`、`groupName`、`token`。命名空间和分组使用 `your_namespace`、`your_group` 占位值，Token 使用 `REPLACE_WITH_GROUP_TOKEN` 占位值。请按服务端配置调整并重新编译，实际凭据不应提交至源码仓库。

在已配置仓颉和 stdx 的终端中，从项目根目录执行：

```shell
cd examples/basic
cjpm update
cjpm run
```

`start()` 在启动重试期间同步等待，注册成功后 Demo 才显示启动完成。达到最大尝试次数时抛出异常并清理资源。配置错误、监听失败、结果存储初始化或恢复失败，以及服务端明确拒绝均不进入启动通信重试。Demo 按回车优雅退出，强制结束进程不会执行正常关闭流程。SDK 与 Demo 不读取客户端配置环境变量，也不自动加载 `.env`、配置文件或命令行配置。客户端配置均在代码中设置；任务的触发规则与业务参数在服务端管理页面配置。

跨机器部署时，将 `bindHost` 设为本机监听地址（例如 `0.0.0.0`），`advertiseHost` 设为服务端可达的客户端真实地址，并开放 `port`（默认 17889）。同机多个实例须使用不同回调端口。

## 全部可配置项

所有配置通过 `ClientConfig()` 创建，并在 `createConfig()` 中显式赋值。修改源码后需重新编译并重启，构造客户端后修改原配置不会动态生效。

下面列的是 SDK 默认值。Demo 的命名空间和分组使用 `your_namespace`、`your_group` 占位值，Token 显式设为待替换占位值；其他参数沿用 SDK 默认值。

### 连接及身份

| 配置字段 | 默认值 | 说明 |
|---|---|---|
| `serverHost` | `127.0.0.1` | 服务端地址，不带协议前缀 |
| `serverPort` | `17888` | 服务端 gRPC 端口，1..65535 |
| `bindHost` | `127.0.0.1` | 客户端监听地址，可按部署需要设为 `0.0.0.0` |
| `advertiseHost` | `127.0.0.1` | 服务端可达的客户端地址，不能使用 `0.0.0.0` |
| `port` | `17889` | 客户端回调端口，1..65535 |
| `namespaceId` | `764d604ec6fc45f68cd92514c40e9e1a` | 命名空间唯一标识 |
| `groupName` | `snail_job_demo_group` | 命名空间下的分组名称 |
| `token` | 官方公开示例 Token | 必须匹配对应命名空间下的分组 Token |

### 调度与资源

| 配置字段 | 默认值 | 说明 |
|---|---|---|
| `heartbeatSeconds` | `10` 秒 | 心跳间隔，1..15 秒 |
| `rpcTimeoutSeconds` | `5` 秒 | 通信／握手超时，至少 1 秒；业务任务超时在服务端配置 |
| `startupMaxAttempts` | `3` | 启动通信最大尝试次数，包含首次；1..100，设为 1 禁用重试 |
| `startupRetryIntervalSeconds` | `2` 秒 | 启动通信失败后的固定间隔，1..300 秒；关闭时中断等待 |
| `maxConcurrentTasks` | `8` | 实例业务函数最大并发，至少 1 |
| `maxConcurrentPerJob` | `4` | 同一 jobId 的最大并发，至少 1 |
| `maxConcurrentPerBatch` | `4` | 同一批次的并发上限，至少 1；同时遵守服务端 parallelNum |
| `maxQueuedTasks` | `1024` | 全局等待任务上限，至少 0；0 禁止排队 |
| `maxQueuedTasksPerJob` | `128` | 同一 jobId 的等待任务上限，至少 0；0 禁止该任务排队 |
| `maxRetainedTasks` | `4096` | 运行中、等待中、待补报及保留终态记录的总容量；不小于最大并发，满时拒绝新调度 |
| `resultRetentionSeconds` | `3600` 秒 | 从任务进入终态计时的记录保留阈值，至少 1 秒；清理还需结果确认且函数退出 |
| `shutdownGraceSeconds` | `10` 秒 | 关闭时排空等待窗口，至少 0 秒；不是关闭流程总耗时上限 |
| `resultStoreDirectory` | `""` | 空值为内存模式；非空启用本机专用目录，恢复已提交终态结果 |
| `maxResultStoreBytes` | `268435456` 字节 | 结果记录与在途预留的逻辑预算，8 MiB..1 TiB；不是物理磁盘配额，空目录模式下仍校验取值 |
| `labels` | 空字典 | 字符串字典，如 `{"app":"example-app","env":"dev"}` |

执行同时受实例、任务和批次上限约束；批次还受服务端 `parallelNum` 限制，缺省或小于 1 时按 1 处理。同一在途批次的任务身份和并行度必须一致。无空闲执行名额时在预算内排队，队列或记录容量满时拒绝新调度；重复请求不重复占用队列。排队时间计入任务超时，排队期间停止或超时不会调用业务函数。

队列按到达顺序选择可执行任务，受限批次不会阻塞其他可执行任务。并发控制不提供 CPU 或内存的进程级隔离。去重记录从终态开始计时，结果确认较晚不会重新计时；只有结果已确认且函数已退出的记录才会被清理。

标签最多 30 个自定义键，键长 1..64，允许 ASCII 字母、数字、下划线、点及连字符；值不允许控制字符。自动合入 `state=up`、`source=cj`，不能改成其他值。最终标签 JSON 不超过 512 UTF-8 字节。代码中可通过 `config.labels["app"] = "example-app"` 追加或覆盖单个标签。

同组的不同应用若注册不同执行器，应在任务与客户端两侧配置一致的应用标签。只在客户端增加标签不会自动限制未配置目标标签的任务；执行器名称注册也不代替实例路由隔离。

### 结果持久化

Demo 默认 `resultStoreDirectory = ""`，采用内存模式。需要重启补报时，设置实例独占、重启后保留且支持硬链接的本机专用目录。启用后 `maxRetainedTasks` 不得超过 1,000,000；实际接收容量同时受记录数和 `maxResultStoreBytes` 约束。

恢复只处理已提交的终态结果及保留期内去重记录，不重新执行业务；排队中、执行中、尚未提交文件的结果和远程日志不在恢复范围内。目录身份与原连接／回调配置绑定，须保持一致；目录中的业务参数和结果明文由部署环境保护。部署条件、磁盘预算与保障边界见 [结果持久化配置与部署](../../README.md#结果持久化配置与部署)。

### 日志

| 配置字段 | 默认值 | 说明 |
|---|---|---|
| `localLogEnabled` | `true` | 本地日志开关 |
| `remoteLogEnabled` | `true` | 任务远程日志开关 |
| `localLogLevel` | `INFO` | 本地最低级别 |
| `remoteLogLevel` | `INFO` | 远程最低级别 |
| `logFormat` | `TEXT` | 本地默认输出格式：TEXT／JSON |
| `logIncludeLocation` | `false` | 是否保留显式传入的位置 |
| `logRedactedValues` | `[]` | 额外脱敏字符串数组；Token 自动脱敏 |
| `maxLogMessageBytes` | `16384` 字节 | 每个日志字段的截断上限，128..16384 |
| `maxBufferedLogs` | `1024` 条 | 远程日志缓冲条数上限，至少 1 |
| `maxBufferedLogBytes` | `8388608` 字节 | 远程日志编码字节预算，1024..67108864 |
| `localLogSink` | `None` | 默认写标准错误流；可对接业务日志系统 |

本地与远程最低日志级别独立生效。日志级别通过 `ClientLogLevel.Trace/Debug/Info/Warn/Error/Off` 设置；格式通过 `ClientLogFormat.Text/Json` 设置，`logFormat` 只控制默认本地输出格式。脱敏数组最多 32 项，每项 1..4096 UTF-8 字节。远程缓冲达到任一上限时丢弃新增日志并报告计数。

自定义本地日志回调示例：

```cangjie
config.localLogSink = Some({ record => eprintln(record.toJsonString()) })
```

回调收到经过级别过滤、脱敏和截断的结构化记录，替代默认控制台输出，因此自定义回调负责最终输出格式。回调必须线程安全、快速返回，不得重入 SDK 日志或关闭方法；文件轮转和外部日志系统的关闭由业务负责。

### 监控与告警

| 配置字段 | 默认值 | 说明 |
|---|---|---|
| `monitoringIntervalSeconds` | `1` 秒 | 快照采样和告警检查间隔，1..60 |
| `alertIntervalSeconds` | `30` 秒 | 同一告警码的最小回调间隔，至少 1 |
| `resultBacklogAlertThreshold` | `32` | 待确认结果数量告警阈值，至少 1 |
| `resultBacklogAlertSeconds` | `30` 秒 | 最老待确认结果年龄告警阈值，至少 1 |
| `metricsSink` | `None` | 周期接收不可变 ClientMetrics 快照 |
| `alertSink` | `None` | 接收 ClientAlert，包含 code、message、metrics |

结果积压在数量或年龄任一阈值达到时告警。相同告警码合并并限频；默认按本地日志配置输出 WARN，可通过 `alertSink` 接入业务告警平台。回调异常被捕获并计数，不改变任务结果。回调应线程安全、快速返回，不可调用 SDK 的 `start()`、`close()` 或 `drain()`；慢回调会延迟后续监控通知，关闭流程也会等待回调退出。

`client.metrics()` 可在启动前、运行中和关闭后读取快照。`toJsonString()` 与 `toPrometheus()` 提供序列化，业务应用自行发布采集端点；SDK 不额外开放监控端口。快照跨组件为近似采样，不作为一致性账本。进程重启会重置累计计数；告警与指标不落盘。

### 服务端任务配置

执行器名称在 `src/handlers.cj` 的 `registerExecutors()` 中注册。Cron、任务业务参数 `jobParams`、任务超时、重试、调度类型和分片数量在服务端管理页面配置，不属于客户端连接配置。

## 在管理页面调度

确认客户端启动完成，选择与 `createConfig()` 一致的命名空间和分组。执行器类型选择 **Go**，执行器名称填写下表中的名称，大小写保持一致。

| 名称 | 推荐操作 | 预期结果 |
|---|---|---|
| `helloCangjie` | 创建集群任务并手动执行，参数填写 `{"name":"张三","recordId":1001}` | 成功；结果回传原始参数 |
| `failCangjie` | 手动执行 | 失败；是否重试由服务端任务配置决定 |
| `slowCangjie` | 超时设置大于 30 秒后执行，再在管理页面停止；也可设置较短超时 | 协作取消；不继续运行完整 30 秒循环 |
| `logCangjie` | 手动执行并查看日志 | 任务成功；日志按本地与远程各自级别过滤 |

`helloCangjie` 接受对象、字符串、数组和 null。仅当参数本身是对象且 `name` 是字符串时输出问候。如果收到的是包含 JSON 文本的字符串，业务需要自行解析和校验。参数日志仅用于演示；实际业务应输出必要字段。

广播、静态分片任务也可以使用 `helloCangjie`。静态分片时，将 `localLogLevel` 或 `remoteLogLevel` 设为 `ClientLogLevel.Debug` 后，可从对应日志观察分片索引和总数；业务数据的分片处理需在任务函数中实现。

## 接入实际业务

- 将业务放入具名处理函数，在 `start()` 前注册。管理页面配置的执行器名称须与注册名称一致。
- `JobContext` 是单次任务的数据；处理函数可能并发执行，共享数据库连接池等对象需满足并发使用要求。
- 在耗时步骤和批处理循环之间调用 `checkCancellation()`，并给数据库或 HTTP 调用设置超时。取消是协作式的，不会强制杀死业务线程。
- 返回 `ExecuteResult.success(...)` 或 `failure(...)`。打印 ERROR 日志本身不会使任务失败，抛出的普通业务异常会由 SDK 转换为失败结果。
- 结合业务唯一键、事务或幂等表处理重复执行。服务端重试不等同于 SDK 对结果上报失败的补报；后者不会重新执行处理函数。
- 启动失败或关闭后重新启动须新建客户端实例。
- 由主流程管理 `pause()`／`resume()`／`drain(timeoutSeconds: 30)`／`close()`，通过 `health()` 判断存活、就绪和积压。暂停只拒绝新调度，已接收任务继续执行；排空超时保持暂停，由应用决定恢复或继续等待。详见 [健康、暂停与排空](../../README.md#健康暂停与排空)。
- 需要重启补报时设置 `resultStoreDirectory`，并保留目录及绑定的连接／回调身份；只恢复已提交的终态，未完成业务和日志不恢复，不承诺断电持久性。详见 [持久化说明](../../README.md#结果持久化配置与部署)。
- 客户端仅连接明文 h2c gRPC 端口，不支持 TLS；完整业务使用要求见 [SDK 说明](../../README.md#业务使用要求与限制)。
