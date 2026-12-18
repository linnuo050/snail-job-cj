/**
 * 任务协议状态、运行预算及配置校验常量。
 *
 * @author hzf01
 * @date 2026-12-18
 */
package snailjob

// 任务协议状态。
// 以 Go 执行器类型接入原生客户端，保持服务端和前端兼容。
const EXECUTOR_TYPE_GO: Int64 = 3
// 集群任务类型。
const TASK_TYPE_CLUSTER: Int64 = 1
// 广播任务类型。
const TASK_TYPE_BROADCAST: Int64 = 2
// 静态分片任务类型。
const TASK_TYPE_STATIC_SHARDING: Int64 = 3
// 服务端任务成功终态。
const TASK_STATUS_SUCCESS: Int64 = 3
// 服务端任务失败终态。
const TASK_STATUS_FAILURE: Int64 = 4
// 服务端任务停止终态，包含超时取消。
const TASK_STATUS_STOPPED: Int64 = 5
// 业务返回值中的成功标记，与任务终态分开表示。
const EXECUTE_RESULT_SUCCESS: Int64 = 1
// 业务返回值中的失败标记。
const EXECUTE_RESULT_FAILURE: Int64 = 0
// SnailJob RPC 应用级接受状态。
const RPC_STATUS_ACCEPTED: Int64 = 1
// SnailJob RPC 应用级拒绝状态。
const RPC_STATUS_REJECTED: Int64 = 0
// HTTP 请求成功状态。
const HTTP_STATUS_OK: UInt16 = 200
// HTTP 未认证拒绝状态。
const HTTP_STATUS_UNAUTHORIZED: UInt16 = 401
// HTTP 权限拒绝状态。
const HTTP_STATUS_FORBIDDEN: UInt16 = 403
// gRPC 成功尾部状态码文本。
const GRPC_STATUS_OK: String = "0"
// gRPC 权限拒绝状态码文本。
const GRPC_STATUS_PERMISSION_DENIED: String = "7"
// gRPC 未认证状态码文本。
const GRPC_STATUS_UNAUTHENTICATED: String = "16"
// 通信协议对应的服务端版本，不是 SDK 发布版本。
const SERVER_PROTOCOL_VERSION: String = "2.0.2"
// 服务端要求的客户端元数据版本。
const CLIENT_METADATA_VERSION: String = "0"

// 运行轮询与内存投递预算。
// 一秒对应的毫秒数。
const MILLISECONDS_PER_SECOND: Int64 = 1000
// 心跳、取消、关闭及监控等待的短轮询毫秒数。
const BACKGROUND_POLL_MILLISECONDS: Int64 = 100
// 短轮询每秒次数，与 100 毫秒间隔配套。
const BACKGROUND_POLLS_PER_SECOND: Int64 = 10
// 结果补报及日志上传循环的轮询毫秒数。
const REPORT_POLL_MILLISECONDS: Int64 = 200
// 首次监听就绪最多轮询次数。
const LISTENER_READY_MAX_POLLS: Int64 = 100
// 首次监听就绪检查的轮询毫秒数。
const LISTENER_READY_POLL_MILLISECONDS: Int64 = 20
// 每次投递失败增加的退避秒数。
const REPORT_RETRY_STEP_SECONDS: Int64 = 2
// 结果及日志投递的最大退避秒数。
const REPORT_RETRY_MAX_SECONDS: Int64 = 30
// 一次上传最多携带的远程日志条数。
const REMOTE_LOG_BATCH_SIZE: Int64 = 32
// 按告警码合并存储的最大待发送种类数。
const MAX_PENDING_ALERT_CODES: Int64 = 32
// 业务结果 JSON 上限 2 MiB，预留任务信封空间。
const MAX_RESULT_BYTES: Int64 = MAX_RPC_BYTES / 2
// 未压缩 unary gRPC 帧头长度：标志 1 字节、长度 4 字节。
const GRPC_FRAME_HEADER_BYTES: Int64 = 5
// gRPC 消息不压缩的帧标志。
const GRPC_UNCOMPRESSED_FLAG: UInt8 = 0
// 接收 RPC 帧使用的单次读取缓冲区大小。
const RPC_READ_CHUNK_BYTES: Int64 = 8192

// 配置与标签边界。
// 心跳允许的最大秒数。
const MAX_HEARTBEAT_SECONDS: Int64 = 15
// 首次启动尝试次数的上限。
const MAX_STARTUP_ATTEMPTS: Int64 = 100
// 首次启动重试间隔的最大秒数。
const MAX_STARTUP_RETRY_SECONDS: Int64 = 300
// 日志字段截断预算的最小字节数。
const MIN_LOG_MESSAGE_BYTES: Int64 = 128
// 日志字段截断预算的最大字节数。
const MAX_LOG_MESSAGE_BYTES: Int64 = 16384
// 远程日志编码缓冲区的最小字节预算。
const MIN_LOG_BUFFER_BYTES: Int64 = 1024
// 远程日志编码缓冲区最大字节预算 64 MiB。
const MAX_LOG_BUFFER_BYTES: Int64 = 64 * 1024 * 1024
// 监控采样间隔的最大秒数。
const MAX_MONITORING_INTERVAL_SECONDS: Int64 = 60
// 允许的自定义标签数量。
const MAX_CUSTOM_LABELS: Int64 = 30
// 单个标签键的最大 UTF-8 字节数。
const MAX_LABEL_KEY_BYTES: Int64 = 64
// 合并保留标签后的 JSON 编码最大字节数。
const MAX_LABEL_JSON_BYTES: Int64 = 512
// 额外日志敏感值的最大条数。
const MAX_LOG_REDACTION_VALUES: Int64 = 32
// 单个额外日志敏感值的最大 UTF-8 字节数。
const MAX_REDACTION_VALUE_BYTES: Int64 = 4096
// ASCII 大写字母 A。
const ASCII_UPPER_START: UInt8 = 65
// ASCII 大写字母 Z。
const ASCII_UPPER_END: UInt8 = 90
// ASCII 小写字母 a。
const ASCII_LOWER_START: UInt8 = 97
// ASCII 小写字母 z。
const ASCII_LOWER_END: UInt8 = 122
// ASCII 数字 0。
const ASCII_DIGIT_START: UInt8 = 48
// ASCII 数字 9。
const ASCII_DIGIT_END: UInt8 = 57
// 标签键允许的下划线。
const ASCII_UNDERSCORE: UInt8 = 95
// 标签键允许的连字符。
const ASCII_HYPHEN: UInt8 = 45
// 标签键允许的点号。
const ASCII_DOT: UInt8 = 46
// ASCII 空格边界，小于该值的字节属于控制字符。
const ASCII_SPACE: UInt8 = 32
// ASCII 删除控制字符。
const ASCII_DELETE: UInt8 = 127
// UTF-8 字节高两位掩码 11000000。
const UTF8_CONTINUATION_MASK: UInt8 = 192
// UTF-8 续字节高两位模式 10000000。
const UTF8_CONTINUATION_TAG: UInt8 = 128
