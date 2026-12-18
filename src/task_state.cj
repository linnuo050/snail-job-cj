package snailjob

import std.sync.AtomicBool
import std.sync.Mutex
import std.time.DateTime
import stdx.encoding.json.JsonObject

/**
 * 单次调度执行状态。执行名额由运行时锁保护，结果投递字段由本对象锁保护。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TaskExecution {
    // request：本次执行最初接收的调度请求。
    let request: DispatchRequest
    // context：本次执行独享的参数、日志和取消上下文。
    let context: JobContext
    // terminal：只允许第一次完成操作设置的终态原子标记。
    let terminal = AtomicBool(false)
    // workerExited：业务工作线程已退出，或排队任务已取消且不会再启动。
    let workerExited = AtomicBool(false)
    // running：是否实际占用执行名额，由运行时锁保护。
    var running = false
    // mutex：保护结果对象、确认标记、投递时间和完成时间的互斥锁。
    private let mutex = Mutex()
    // report：终态结果协议对象，由本对象结果锁保护。
    private var report: ?JsonObject = None
    // reported：服务端是否已确认本次终态结果。
    private var reported = false
    // attempts：本结果的上传失败次数，用于重试退避。
    private var attempts: Int64 = 0
    // nextReport：下一次允许上传的时间，用于失败退避。
    private var nextReport = DateTime.now()
    // finishedAt：首次进入终态的时间，用于保留时长和积压年龄计算。
    private var finishedAt = DateTime.now()

    /**
     * 关联原始调度及独享业务上下文，执行和结果投递状态从初始值开始。
     * @param request 本次执行最初接收的调度请求。
     * @param context 本次执行独享的参数、日志和取消上下文。
     */
    init(request: DispatchRequest, context: JobContext) {
        this.request = request
        this.context = context
    }

    /**
     * 在结果锁内只提交一次终态，记录结果与结束时间后发布终态原子标记。
     * @param payload 首次提交终态时保存的可上报结果对象。
     * @return 仅第一次成功提交终态返回 true，已有终态时返回 false。
     */
    func complete(payload: JsonObject): Bool {
        synchronized(mutex) {
            if (terminal.load()) {
                return false
            }
            report = payload
            finishedAt = DateTime.now()
            terminal.store(true)
            return true
        }
    }

    /**
     * 取得未确认且已到重试时间的结果，未到时间时不投递。
     * @return 可上传的结果对象；未完成、已确认或未到重试时间时返回 None。
     */
    func dueReport(): ?JsonObject {
        synchronized(mutex) {
            if (!reported && DateTime.now() >= nextReport) {
                return report
            }
            return None
        }
    }

    /**
     * 在锁内标记服务端已明确确认终态结果。
     */
    func acknowledge(): Unit {
        synchronized(mutex) {
            reported = true
        }
    }
    /**
     * 增加失败次数并设置结果补报退避时间，最大间隔为 30 秒。
     */
    func defer(): Unit {
        synchronized(mutex) {
            attempts++
            nextReport = DateTime.now() + Duration.second * min(attempts * REPORT_RETRY_STEP_SECONDS,
                REPORT_RETRY_MAX_SECONDS)
        }
    }
    /**
     * 检查任务是否已终态但尚未得到服务端结果确认。
     */
    func pendingResult(): Bool {
        synchronized(mutex) {
            return terminal.load() && !reported
        }
    }
    /**
     * 计算未确认结果的等待秒数，未终态或已确认时返回 0。
     */
    func pendingAgeSeconds(): Int64 {
        synchronized(mutex) {
            if (!terminal.load() || reported) {
                return 0
            }
            return max(0, (DateTime.now() - finishedAt).toMilliseconds() / MILLISECONDS_PER_SECOND)
        }
    }
    /**
     * 仅当结果确认、业务退出且超过终态保留阈值时允许清理。
     * @param retentionSeconds 终态记录的保留时间阈值，单位秒。
     * @return 满足确认、实际退出及终态保留时间三个条件时返回 true。
     */
    func expired(retentionSeconds: Int64): Bool {
        synchronized(mutex) {
            return reported && workerExited.load() && DateTime.now() - finishedAt > Duration.second * retentionSeconds
        }
    }
}
