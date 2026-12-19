/**
 * 结果存储格式、空间预算及恢复校验边界。
 *
 * @author hzf01
 * @date 2026-12-18
 */
package snailjob

// RESULT_STORE_MAGIC：当前结果文件的格式版本标记。
const RESULT_STORE_MAGIC: String = "SJRESULT1"
// RESULT_ACK_MAGIC：服务端确认标记的格式版本。
const RESULT_ACK_MAGIC: String = "SJACK1:"
// RESULT_STORE_IDENTITY：目录身份文件名。
const RESULT_STORE_IDENTITY: String = "identity.sjr"
// RESULT_STORE_LEASE：用于保护异常监听退出后的仍存活写入者。
const RESULT_STORE_LEASE: String = "writer.sjr"
// RESULT_TEMP_PREFIX：标准库独占临时文件的固定前缀。
const RESULT_TEMP_PREFIX: String = "tmpFile"
// MAX_STORE_RECORD_BYTES：单条结果记录的恢复读取上限。
const MAX_STORE_RECORD_BYTES: Int64 = 8 * 1024 * 1024
// STORE_RECORD_OVERHEAD_BYTES：身份、时间及结果信封的预留空间。
const STORE_RECORD_OVERHEAD_BYTES: Int64 = 4096
// MAX_STORE_HEADER_BYTES：校验头的最大字节数。
const MAX_STORE_HEADER_BYTES: Int64 = 128
// MAX_STORE_IDENTITY_BYTES：目录身份文件的最大读取字节数。
const MAX_STORE_IDENTITY_BYTES: Int64 = 16384
// MAX_STORED_HOST_ID_BYTES：稳定客户端实例标识的最大 UTF-8 字节数。
const MAX_STORED_HOST_ID_BYTES: Int64 = 64
// MAX_STORE_ACK_BYTES：单个确认标记的最大字节数。
const MAX_STORE_ACK_BYTES: Int64 = 256
// MAX_RESULT_STORE_BYTES：可配置结果存储预算上限，一 TiB。
const MAX_RESULT_STORE_BYTES: Int64 = 1024 * 1024 * 1024 * 1024
// MAX_PERSISTED_TASKS：限制恢复扫描及文件名集合的最大记录数。
const MAX_PERSISTED_TASKS: Int64 = 1000000
// STORE_FILES_PER_RECORD：结果、确认和临时文件的扫描预算系数。
const STORE_FILES_PER_RECORD: Int64 = 3
// STORE_EXTRA_FILES：目录身份及中断写入临时文件的额外扫描预算。
const STORE_EXTRA_FILES: Int64 = 16
// ADLER_MODULUS：Adler-32 校验算法的质数模数。
const ADLER_MODULUS: UInt64 = 65521
// ADLER_HIGH_BITS：Adler-32 高位累加器的位移。
const ADLER_HIGH_BITS: UInt64 = 16
// STORE_LINE_FEED：文件校验头和数据之间的换行字节。
const STORE_LINE_FEED: UInt8 = 10
// MAX_STORE_FUTURE_MILLISECONDS：恢复时允许的时钟回拨偏差，一天。
const MAX_STORE_FUTURE_MILLISECONDS: Int64 = 86400000
// MAX_DRAIN_TIMEOUT_SECONDS：单次排空等待的最大可配置秒数。
const MAX_DRAIN_TIMEOUT_SECONDS: Int64 = 86400
// DEFAULT_DRAIN_TIMEOUT_SECONDS：未显式指定时的排空等待秒数。
const DEFAULT_DRAIN_TIMEOUT_SECONDS: Int64 = 30
// HEALTH_HEARTBEAT_INTERVALS：通信健康状态允许的心跳间隔倍数。
const HEALTH_HEARTBEAT_INTERVALS: Int64 = 3
// MAX_HEALTH_RPC_ALLOWANCE_SECONDS：健康新鲜度计算采用的单次 RPC 补偿上限。
const MAX_HEALTH_RPC_ALLOWANCE_SECONDS: Int64 = 300

// MAX_STORE_WRITER_PID：标准进程查询支持的最大进程编号。
const MAX_STORE_WRITER_PID: Int64 = 2147483647
// HEALTH_CONTROL_RPC_COUNT：一次完整同步包含心跳和执行器注册两次调用。
const HEALTH_CONTROL_RPC_COUNT: Int64 = 2
