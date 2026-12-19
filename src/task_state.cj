package snailjob

import std.sync.{AtomicBool, Mutex}
import std.time.DateTime
import stdx.encoding.json.JsonObject

/**
 * 单次执行的终态和补报状态；结果状态锁不执行磁盘或网络 I/O。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TaskExecution {
    // request：本次执行最初接收的调度请求。
    let request: DispatchRequest
    // context：本次执行独享的参数、日志和取消上下文。
    let context: JobContext
    // terminal：只允许第一个候选结果提交终态。
    let terminal = AtomicBool(false)
    // workerExited：业务函数已经退出，或排队任务不会再启动。
    let workerExited = AtomicBool(false)
    // running：实际占用执行名额的标记，由运行时锁保护。
    var running = false
    // durable：是否要求先持久化再上传结果。
    private let durable: Bool
    // mutex：保护候选结果、确认标记和退避时间，不跨越 I/O。
    private let mutex = Mutex()
    // persistenceMutex：串行化同一任务的结果持久化尝试。
    private let persistenceMutex = Mutex()
    // persisted：终态候选是否已经完成存储提交。
    private let persisted = AtomicBool(true)
    // report：只由第一次完成操作设置的冻结结果报文。
    private var report: ?JsonObject = None
    // reported：服务端及本地确认标记均已提交。
    private var reported = false
    // attempts：结果投递连续失败次数。
    private var attempts: Int64 = 0
    // nextReport：下一次允许结果补报的时间。
    private var nextReport = DateTime.now()
    // finishedAtMillis：首次进入终态的 Unix 毫秒时间，重启恢复不重置。
    private var finishedAtMillis = DateTime.now().toUnixTimeStamp().toMilliseconds()

    /**
     * 关联原始调度和业务上下文。
     * @param request 本次任务的原始调度请求。
     * @param context 本次任务独享的业务上下文。
     * @param durable 是否要求结果在上传前持久化。
     */
    init(request: DispatchRequest, context: JobContext, durable!: Bool = false) {
        this.request = request
        this.context = context
        this.durable = durable
    }

    /**
     * 恢复已有终态；标记工作线程已退出，任何情况下都不重跑业务。
     * @param record 已通过文件和身份校验的存储记录。
     * @param context 只用于保留恢复任务身份的上下文。
     */
    static func restore(record: StoredResult, context: JobContext): TaskExecution {
        // task：仅参与去重、补报及保留期清理的恢复记录。
        let task = TaskExecution(record.request, context, durable: true)
        task.report = record.report
        task.finishedAtMillis = record.finishedAtMillis
        task.reported = record.acknowledged
        task.terminal.store(true)
        task.persisted.store(true)
        task.workerExited.store(true)
        context.cancel()
        return task
    }

    /**
     * 在状态锁内提交唯一内存终态，上传前仍须通过持久化门禁。
     * @param payload 已经冻结的终态报文。
     * @return 首次提交返回 true，已有终态返回 false。
     */
    func complete(payload: JsonObject): Bool {
        synchronized(mutex) {
            if (terminal.load()) {
                return false
            }
            report = payload
            finishedAtMillis = DateTime.now().toUnixTimeStamp().toMilliseconds()
            persisted.store(!durable)
            terminal.store(true)
            return true
        }
    }

    /**
     * 在独立持久化锁内提交结果，不持有供指标查询使用的状态锁。
     * @param store 当前运行时拥有的结果存储。
     * @throws Exception 尚无终态结果或结果写入失败。
     */
    func persist(store: ResultStore): Unit {
        if (persisted.load()) {
            return
        }
        synchronized(persistenceMutex) {
            if (persisted.load()) {
                return
            }
            // record：在短状态锁内取得的不可变终态记录。
            let record = synchronized(mutex) {
                StoredResult(request, report ?? throw IllegalStateException("Missing terminal result"), finishedAtMillis)
            }
            store.save(record)
            persisted.store(true)
        }
    }

    /** 判断已完成任务是否仍有尚未成功提交的结果，不执行 I/O。 */
    func pendingPersistence(): Bool {
        terminal.load() && !persisted.load()
    }

    /**
     * 获取已到重试时间的结果候选；调用方上传前必须调用 persist。
     * @return 未确认且到期的结果，否则返回 None。
     */
    func dueReport(): ?JsonObject {
        synchronized(mutex) {
            if (!reported && DateTime.now() >= nextReport) {
                return report
            }
            return None
        }
    }

    /** 仅在服务端确认和本地确认文件均完成后更新内存确认状态。 */
    func acknowledge(): Unit {
        synchronized(mutex) {
            reported = true
        }
    }

    /** 增加失败次数并设置有上限的补报退避。 */
    func defer(): Unit {
        synchronized(mutex) {
            attempts = min(attempts + 1, REPORT_RETRY_MAX_SECONDS)
            nextReport = DateTime.now() + Duration.second * min(attempts * REPORT_RETRY_STEP_SECONDS,
                REPORT_RETRY_MAX_SECONDS)
        }
    }

    /** 判断终态结果是否仍未获得完整确认。 */
    func pendingResult(): Bool {
        synchronized(mutex) {
            return terminal.load() && !reported
        }
    }

    /** 读取待确认结果年龄，未来时间或未终态结果按零计。 */
    func pendingAgeSeconds(): Int64 {
        synchronized(mutex) {
            if (!terminal.load() || reported) {
                return 0
            }
            return max(0, (DateTime.now().toUnixTimeStamp().toMilliseconds() - finishedAtMillis) /
                MILLISECONDS_PER_SECOND)
        }
    }

    /**
     * 只允许清理已确认、业务已退出且超过保留期的记录。
     * @param retentionSeconds 从终态开始计算的保留秒数。
     */
    func expired(retentionSeconds: Int64): Bool {
        synchronized(mutex) {
            return reported && workerExited.load() &&
                Duration.millisecond * (DateTime.now().toUnixTimeStamp().toMilliseconds() - finishedAtMillis) >
                Duration.second * retentionSeconds
        }
    }
}
