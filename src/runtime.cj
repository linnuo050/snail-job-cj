package snailjob

import std.collection.{ArrayList, HashMap}
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.DateTime
import stdx.encoding.json.{JsonBool, JsonInt, JsonObject, JsonString, JsonValue}

/**
 * 管理任务接收、调度、执行和终态记录。共享状态由运行时锁保护，业务回调在锁外调用。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TaskRuntime {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config: ClientConfig
    // transport：复用控制与数据连接的 RPC 传输层。
    let transport: RpcTransport
    // logger：负责日志过滤、脱敏和本地输出的适配器。
    let logger: ClientLogger
    // telemetry：任务、通信及告警的监控计数器。
    let telemetry: ClientTelemetry
    // logs：本地和远程任务日志的统一入口。
    let logs: RemoteLogBuffer
    // reporter：只上传结果、不重新执行业务的投递器。
    let reporter: TaskResultReporter
    // store：在回调端口独占期间持有的可选结果存储。
    let store: ResultStore
    // lifecycle：提供接收门禁和健康快照的生命周期状态。
    private let lifecycle: ClientLifecycle
    // executing：是否继续推进已经接收的等待任务，主动暂停不改变此标记。
    private let executing = AtomicBool(false)
    // recovered：本次启动恢复的终态记录数。
    private let recovered = AtomicInt64(0)
    // mutex：保护执行器映射、去重记录及调度名额；业务函数在锁外执行。
    private let mutex = Mutex()
    // handlers：执行器名称到业务处理函数的映射。
    private let handlers = HashMap<String, JobHandler>()
    // tasks：按去重键保留的执行记录，包含未过期终态。
    private let tasks = HashMap<String, TaskExecution>()
    // scheduler：在运行时锁内管理名额与队列的调度器。
    private let scheduler: TaskScheduler
    // accepting：是否允许接收新的业务调度。
    private let accepting = AtomicBool(false)
    // running：是否继续执行日志、结果补报和超时检查循环。
    private let running = AtomicBool(false)
    // reportWorker：结果补报和过期记录清理的后台执行句柄。
    private var reportWorker: ?Future<Unit> = None
    // logWorker：远程日志批量上传的后台执行句柄。
    private var logWorker: ?Future<Unit> = None
    // cancellationWorker：任务截止时间检查的后台执行句柄。
    private var cancellationWorker: ?Future<Unit> = None

    /**
     * 保存配置及依赖，创建调度器、日志队列和结果投递器，启动前不接收任务。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     * @param transport 复用控制与数据连接的 RPC 传输层。
     * @param logger 负责日志过滤、脱敏和本地输出的适配器。
     * @param telemetry 任务、通信及告警的监控计数器。
     * @param lifecycle 当前客户端的生命周期与通信健康状态。
     */
    init(config: ClientConfig, transport: RpcTransport, logger: ClientLogger, telemetry: ClientTelemetry,
        lifecycle: ClientLifecycle) {
        this.config = config
        this.transport = transport
        this.logger = logger
        this.telemetry = telemetry
        this.lifecycle = lifecycle
        store = ResultStore(config)
        scheduler = TaskScheduler(config)
        logs = RemoteLogBuffer(config, logger, telemetry)
        reporter = TaskResultReporter(transport, logger, telemetry, store)
    }
    /**
     * 在监听端口独占后恢复终态记录，恢复过程不取得业务执行名额。
     * @throws Exception 目录或恢复记录不满足身份、完整性和容量约束。
     */
    func prepare(): Unit {
        // records：完整校验后一次性交给运行时的恢复集合。
        let records = store.open(candidateHostId: transport.hostId)
        if (store.enabled) {
            transport.restoreHostId(store.restoredHostId())
        }
        synchronized(mutex) {
            for (record in records) {
                tasks[record.request.key] = TaskExecution.restore(record, taskContext(record.request))
            }
            recovered.store(records.size)
        }
    }

    /**
     * 注册非空且唯一的业务执行器；由公共客户端保证在启动前调用。
     * @param name 待注册的业务执行器名称。
     * @param handler 与执行器名称关联的业务处理函数。
     * @throws IllegalArgumentException 执行器名称为空或已经注册。
     */
    func register(name: String, handler: JobHandler): Unit {
        synchronized(mutex) {
            if (name.isEmpty() || handlers.contains(name)) {
                throw IllegalArgumentException("Empty or duplicate executor name")
            }
            handlers[name] = handler
        }
    }
    /**
     * 在锁内复制已注册执行器名称，避免暴露内部映射。
     */
    func executorNames(): Array<String> {
        synchronized(mutex) {
            return handlers.keys().toArray()
        }
    }
    /**
     * 开启任务接收，启动结果补报、日志上传和超时检查线程。
     */
    func start(): Unit {
        running.store(true)
        executing.store(true)
        accepting.store(true)
        reportWorker = spawn {reportLoop()}
        logWorker = spawn {
            while (running.load()) {
                logs.flush(transport)
                sleep(Duration.millisecond * REPORT_POLL_MILLISECONDS)
            }
        }
        cancellationWorker = spawn {cancellationLoop()}
    }
    /**
     * 接收调度请求；拒绝时增加计数并合并告警，再向调用方抛出异常。
     * @param request 服务端下发且已解析身份的调度请求。
     * @return 接收成功返回 true；拒绝会计入指标并向调用者抛出异常。
     */
    func dispatch(request: DispatchRequest): Bool {
        try {
            return admit(request)
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            telemetry.rejectedTasks.fetchAdd(1)
            telemetry.signal("task_rejected",
                "Task admission rejected; inspect capacity, identity and executor configuration")
            throw e
        }
    }
    /**
     * 在锁内校验容量、去重和预留名额，离开锁后再启动业务。
     * @param request 服务端下发且已解析身份的调度请求。
     * @return 接收或识别到同身份重复调度时返回 true；拒绝时抛出异常。
     * @throws IllegalArgumentException 调度身份冲突、执行器未知或任务类型不受支持。
     * @throws IllegalStateException 客户端尚未就绪、正在关闭或容量预算耗尽。
     */
    private func admit(request: DispatchRequest): Bool {
        validateDispatch(request)
        // launch：离开运行时锁后需要启动的任务记录。
        var launch: ?TaskExecution = None
        synchronized(mutex) {
            // existing：同一去重键对应的已保留执行记录。
            if (let Some(existing) <- tasks.get(request.key)) {
                if (!sameJson(existing.request.raw, request.raw)) {
                    throw IllegalArgumentException("Conflicting duplicate dispatch")
                }
                telemetry.duplicateDispatches.fetchAdd(1)
                return true
            }
            // allowed：生命周期门禁采样，避免短路表达式隐含状态查询。
            let allowed = lifecycle.admissionAllowed()
            if (!accepting.load() || !allowed || !store.healthy()) {
                throw IllegalStateException("Client is not ready for new dispatch")
            }
            if (!handlers.contains(request.executorInfo)) {
                throw IllegalArgumentException("Unknown executor")
            }
            if (tasks.size >= config.maxRetainedTasks) {
                throw IllegalStateException("Retained task capacity reached")
            }
            // context：绑定当前请求身份、日志和取消信号的业务上下文。
            let context = taskContext(request)
            // task：当前执行记录，持有请求、上下文及结果投递状态。
            let task = TaskExecution(request, context, durable: store.enabled)
            // 先预留结果空间，再尝试取得调度名额。
            store.reserve(request)
            // ready：预留失败时归还结果存储空间，避免预算泄漏。
            let ready = try {
                scheduler.admit(task)
            } catch (error: Exception) {
                store.releaseReservation(request.key)
                throw error
            }
            tasks[request.key] = task
            telemetry.acceptedTasks.fetchAdd(1)
            if (ready) {
                launch = task
            }
        }
        // task：当前执行记录，持有请求、上下文及结果投递状态。
        if (let Some(task) <- launch) {
            submit([task])
        }
        return true
    }

    /**
     * 校验服务端调度的身份、执行器类型和任务类型。
     * @param request 已经解析任务身份的调度请求。
     * @throws IllegalArgumentException 分组身份、执行器类型或任务类型不受支持。
     */
    private func validateDispatch(request: DispatchRequest): Unit {
        if (textField(request.raw, "namespaceId") != config.namespaceId || textField(request.raw, "groupName") != config
            .groupName) {
            throw IllegalArgumentException("Namespace or group mismatch")
        }
        if (numberField(request.raw, "executorType") != EXECUTOR_TYPE_GO) {
            throw IllegalArgumentException("Select executor type Go (3) for this Cangjie client")
        }
        if (request.taskType < TASK_TYPE_CLUSTER || request.taskType > TASK_TYPE_STATIC_SHARDING) {
            throw IllegalArgumentException("Only cluster, broadcast and static sharding tasks are supported")
        }
        // 当前版本未实现工作流上下文和结果语义，明确拒绝此类调度。
        if (numberField(request.raw, "workflowTaskBatchId") > 0) {
            throw IllegalArgumentException("Workflow execution is not supported in this release")
        }
    }
    /**
     * 绑定任务身份和日志回调，恢复记录的上下文不会交给业务执行器。
     * @param request 需要绑定上下文的原始调度请求。
     */
    private func taskContext(request: DispatchRequest): JobContext {
        return JobContext(request, {
            level, message, location, detail => logs.write(request, level, message, location: location, detail: detail)
        })
    }

    /**
     * 启动已预留名额的任务，线程创建失败时提交失败结果并释放名额。
     * @param selected 已取得执行名额、待在锁外启动的任务集合。
     */
    private func submit(selected: Array<TaskExecution>): Unit {
        // pending：已预留名额、待启动的任务列表；启动失败释放出的任务继续追加到末尾。
        let pending = ArrayList<TaskExecution>()
        pending.add(all: selected)
        // index：待启动列表的当前扫描位置。
        var index: Int64 = 0
        while (index < pending.size) {
            // task：当前执行记录，持有请求、上下文及结果投递状态。
            let task = pending[index]
            index++
            try {
                spawn {execute(task)}
                ()
            } catch (e: Exception) {
                // e：工作线程创建异常；任务结果仅使用固定说明，不传播异常详情。
                finish(task, ExecuteResult.failure("Failed to launch task worker"), TASK_STATUS_FAILURE)
                task.workerExited.store(true)
                pending.add(all: release(task))
            }
        }
    }
    /**
     * 调用业务函数并转换结果，函数实际退出时释放名额并推进等待队列。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     */
    private func execute(task: TaskExecution): Unit {
        try {
            task.context.checkCancellation()
            task.context.info("Task started: ${task.request.executorInfo}")
            // result：业务函数返回的成功标记、说明及 JSON 结果。
            let result = handlers[task.request.executorInfo](task.context)
            if (task.context.timedOut()) {
                finish(task, ExecuteResult.failure("Task execution timed out"), TASK_STATUS_STOPPED)
            } else {
                finish(task, result, if (result.succeeded) {
                    TASK_STATUS_SUCCESS
                } else {
                    TASK_STATUS_FAILURE
                })
            }
        } catch (e: Exception) {
            // e：当前捕获的异常，记录前须经过脱敏。
            finish(task, ExecuteResult.failure(logger.sanitize(e.message)), if (task.context.isCancelled()) {
                TASK_STATUS_STOPPED
            } else {
                TASK_STATUS_FAILURE
            })
        } finally {
            task.workerExited.store(true)
            submit(release(task))
        }
    }
    /**
     * 业务函数实际退出后回收执行名额，并选择下一批可运行任务。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     */
    private func release(task: TaskExecution): Array<TaskExecution> {
        synchronized(mutex) {
            scheduler.release(task)
            if (executing.load()) {
                return scheduler.readyTasks()
            }
            return Array<TaskExecution>()
        }
    }
    /**
     * 先冻结可上报结果再竞争唯一终态，取消排队记录但不提前释放运行名额。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     * @param result 业务函数返回的成功标记、说明及 JSON 结果。
     * @param status 本次候选终态，3 成功、4 失败、5 停止。
     */
    private func finish(task: TaskExecution, result: ExecuteResult, status: Int64): Unit {
        // frozenResult：已经序列化并隔离可变引用的业务结果。
        let frozenResult = freezeResult(result)
        // finalStatus：最终任务状态，3 成功、4 失败、5 停止。
        let finalStatus = if (status == TASK_STATUS_STOPPED) {
            TASK_STATUS_STOPPED
        } else {
            if (numberField(frozenResult, "status") == EXECUTE_RESULT_SUCCESS) {
                TASK_STATUS_SUCCESS
            } else {
                TASK_STATUS_FAILURE
            }
        }
        // report：本次候选终态对应的服务端结果报文。
        let report = buildResultReport(task, frozenResult, finalStatus)
        if (!task.complete(report)) {
            return
        }
        try {
            reporter.persist(task)
        } catch (error: Exception) {
            // error：内存终态保留供后台重试，上传前仍须完成持久化。
            telemetry.signal("result_store_failed", "Result storage unavailable; new tasks are rejected")
            logger.log(ClientLogLevel.Error, "Result retained in memory for persistence retry", detail: error.message)
        }
        match {
            case finalStatus == TASK_STATUS_SUCCESS => telemetry.succeededTasks.fetchAdd(1)
            case finalStatus == TASK_STATUS_FAILURE => telemetry.failedTasks.fetchAdd(1)
            case _ => telemetry.stoppedTasks.fetchAdd(1)
        }
        // selected：已取得执行名额、待在锁外启动的任务集合。
        let selected = synchronized(mutex) {
            if (scheduler.cancelQueued(task)) {
                task.workerExited.store(true)
            }
            if (executing.load()) {
                scheduler.readyTasks()
            } else {
                Array<TaskExecution>()
            }
        }
        submit(selected)
        logs.write(task.request, if (finalStatus == TASK_STATUS_SUCCESS) {
            "INFO"
        } else {
            "ERROR"
        }, textField(frozenResult, "message"))
    }

    /**
     * 冻结业务结果；序列化失败或超过大小预算时转换为可上报的失败结果。
     * @param result 业务函数返回的结果。
     */
    private func freezeResult(result: ExecuteResult): JsonObject {
        return try {
            // encoded：用于长度校验或构造副本的序列化 JSON。
            let encoded = result.toJson().toJsonString()
            if (encoded.size > MAX_RESULT_BYTES) {
                ExecuteResult.failure("Execution result exceeded 2 MiB").toJson()
            } else {
                objectValue(JsonValue.fromStr(encoded))
            }
        } catch (_: Exception) {
            ExecuteResult.failure("Execution result could not be serialized").toJson()
        }
    }

    /**
     * 根据原始调度身份和候选终态构建服务端结果报文。
     * @param task 保留原始调度身份的任务记录。
     * @param frozenResult 已经冻结的业务结果对象。
     * @param finalStatus 本次候选任务终态。
     */
    private func buildResultReport(task: TaskExecution, frozenResult: JsonObject, finalStatus: Int64): JsonObject {
        // raw：当前任务最初接收的完整调度对象。
        let raw = task.request.raw
        return jsonObject(
            [("jobId", JsonInt(task.request.jobId)), ("taskBatchId", JsonInt(task.request.taskBatchId)),
                ("taskId", JsonInt(task.request.taskId)), ("groupName", JsonString(config.groupName)),
                ("taskType", JsonInt(task.request.taskType)), ("taskStatus", JsonInt(finalStatus)),
                ("executeResult", frozenResult), ("retryScene", raw.get("retryScene") ?? JsonInt(0)),
                ("retryStatus", raw.get("retryStatus") ?? JsonBool(false)), ("wfContext", JsonString("{}"))])
    }
    /**
     * 对指定批次发出协作式取消并提交停止终态，不强制终止业务线程。
     * @param argument 从 RPC 参数数组取出的首个对象。
     * @throws IllegalArgumentException 停止指令的分组或批次身份非法。
     */
    func stopBatch(argument: JsonObject): Unit {
        if (textField(argument, "groupName") != config.groupName) {
            throw IllegalArgumentException("Stop group mismatch")
        }
        // batchId：当前操作的任务批次标识。
        let batchId = numberField(argument, "taskBatchId")
        if (batchId <= 0) {
            throw IllegalArgumentException("Invalid batch ID")
        }
        // task：当前执行记录，持有请求、上下文及结果投递状态。
        for (task in snapshotTasks()) {
            if (task.request.taskBatchId == batchId) {
                task.context.cancel()
                finish(task, ExecuteResult.failure("Task stopped by server"), TASK_STATUS_STOPPED)
            }
        }
    }
    /**
     * 在锁内复制执行记录引用，后续扫描不占用运行时锁。
     */
    private func snapshotTasks(): Array<TaskExecution> {
        synchronized(mutex) {
            return tasks.values().toArray()
        }
    }
    /**
     * 周期扫描截止时间，超时后设置取消信号并尝试提交停止终态。
     */
    private func cancellationLoop(): Unit {
        while (running.load()) {
            // task：当前执行记录，持有请求、上下文及结果投递状态。
            for (task in snapshotTasks()) {
                if (!task.terminal.load() && task.context.timedOut()) {
                    task.context.cancel()
                    finish(task, ExecuteResult.failure("Task execution timed out"), TASK_STATUS_STOPPED)
                }
            }
            sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
        }
    }
    /**
     * 持续补报结果，清理已确认、业务已退出且超过保留阈值的记录。
     */
    private func reportLoop(): Unit {
        while (running.load()) {
            reporter.flush(snapshotTasks(), {=> running.load()})
            cleanupExpired()
            sleep(Duration.millisecond * REPORT_POLL_MILLISECONDS)
        }
    }
    /** 清理文件时不持有运行时锁，失败记录保留供下一轮重试。 */
    private func cleanupExpired(): Unit {
        for (task in snapshotTasks()) {
            if (!task.expired(config.resultRetentionSeconds)) {
                continue
            }
            try {
                store.removeConfirmed(task.request.key)
                synchronized(mutex) {
                    tasks.remove(task.request.key)
                }
            } catch (error: Exception) {
                // error：已确认结果清理失败不会丢弃内存保留记录。
                telemetry.signal("result_store_failed", "Result cleanup failed; record retained")
                logger.log(ClientLogLevel.Error, "Result cleanup retained for retry", detail: error.message)
            }
        }
    }

    /** 只暂停新接收，不停止已经取得名额和已经排队的任务。 */
    func pause(): Unit {
        synchronized(mutex) {
            accepting.store(false)
        }
    }

    /**
     * 解除手动接收门禁，实际接收仍检查生命周期、通信和存储。
     * @throws IllegalStateException 任务运行时尚未启动或已进入关闭流程。
     */
    func resume(): Unit {
        synchronized(mutex) {
            if (!running.load() || !executing.load()) {
                throw IllegalStateException("Runtime is not running")
            }
            accepting.store(true)
        }
    }

    /**
     * 等待已接收任务、结果及日志排空，不取消业务，不持有生命周期锁。
     * @param timeoutSeconds 允许等待的秒数，由公共入口校验。
     * @return 排空且仍保持主动暂停时返回 true，超时、恢复或关闭返回 false。
     */
    func awaitDrain(timeoutSeconds: Int64): Bool {
        // polls：采用相对等待次数，避免系统时间调整改变排空期限。
        let polls = timeoutSeconds * BACKGROUND_POLLS_PER_SECOND
        for (index in 0..=polls) {
            if (!lifecycle.paused()) {
                return false
            }
            if (health().isDrained) {
                return true
            }
            if (index < polls) {
                sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
            }
        }
        return false
    }

    /** 组合轻量生命周期状态与当前运行指标，不执行磁盘或网络 I/O。 */
    func health(): ClientHealth {
        // pending：只读取原子持久化标记，不等待结果文件写入。
        var pending: Int64 = 0
        for (task in snapshotTasks()) {
            if (task.pendingPersistence()) {
                pending++
            }
        }
        return lifecycle.health(metrics(), store, recovered.load(), pending)
    }

    /** 在所有投递线程结束后关闭存储，再由客户端释放回调端口。 */
    func closeStore(): Unit {
        store.close()
    }

    /**
     * 在运行时锁内汇总任务状态，再结合日志队列和累计计数生成快照。
     */
    func metrics(): ClientMetrics {
        // active：实际占用执行槽位的数量。
        var active: Int64 = 0
        // queued：已接收且仍在等待执行的数量。
        var queued: Int64 = 0
        // retained：采样时保留的执行记录总数。
        var retained: Int64 = 0
        // pending：采样时已终态但服务端尚未确认的结果数量。
        var pending: Int64 = 0
        // oldest：最老待确认结果的等待秒数。
        var oldest: Int64 = 0
        synchronized(mutex) {
            active = scheduler.active
            queued = scheduler.queued
            retained = tasks.size
            // task：当前执行记录，持有请求、上下文及结果投递状态。
            for (task in tasks.values()) {
                if (task.pendingResult()) {
                    pending++
                    oldest = max(oldest, task.pendingAgeSeconds())
                }
            }
        }
        // logStats：日志队列条数与字节占用快照。
        let logStats = logs.stats()
        return telemetry.sample(activeTasks: active, queuedTasks: queued, retainedTasks: retained,
            pendingResults: pending, oldestPendingResultSeconds: oldest, bufferedLogs: logStats.count,
            bufferedLogBytes: logStats.bytes)
    }
    /**
     * 停止接收并取消全部任务，在宽限窗口内保持投递线程以排空结果及日志。
     */
    func stop(): Unit {
        accepting.store(false)
        executing.store(false)
        // task：当前执行记录，持有请求、上下文及结果投递状态。
        for (task in snapshotTasks()) {
            task.context.cancel()
            finish(task, ExecuteResult.failure("Client shutting down"), TASK_STATUS_STOPPED)
        }
        // until：等待操作的截止时刻。
        let until = DateTime.now() + Duration.second * config.shutdownGraceSeconds
        while (DateTime.now() < until) {
            // snapshot：当前采样得到的状态快照。
            let snapshot = metrics()
            if (snapshot.activeTasks == 0 && snapshot.queuedTasks == 0 && snapshot.pendingResults == 0 && logs.empty()) {
                break
            }
            sleep(Duration.millisecond * BACKGROUND_POLL_MILLISECONDS)
        }
        running.store(false)
    }
    /**
     * 等待后台线程结束，仍有未确认结果时发出关闭告警。
     */
    func join(): Unit {
        reportWorker?.get()
        logWorker?.get()
        cancellationWorker?.get()
        if (metrics().pendingResults > 0) {
            telemetry.signal("shutdown_unreported",
                "Client closed with unacknowledged task results; inspect persistence configuration")
            logger.log(ClientLogLevel.Error, "Shutdown: task results remain unacknowledged")
        }
    }
}
