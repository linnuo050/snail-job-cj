package snailjob

import std.collection.{ArrayList, HashMap}

/**
 * 单个任务的运行和排队名额，由运行时互斥锁保护。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class JobSlots {
    // active：当前作用域实际占用的执行名额，由运行时锁保护。
    var active: Int64 = 0
    // queued：当前作用域占用的排队名额，由运行时锁保护。
    var queued: Int64 = 0
}

/**
 * 单个批次的任务归属、服务端并发限制和名额，由运行时互斥锁保护。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class BatchSlots {
    // jobId：服务端任务标识，使用 64 位整数保持精度。
    let jobId: Int64
    // parallelism：批次首次接收时确定的服务端并发上限。
    let parallelism: Int64
    // active：当前作用域实际占用的执行名额，由运行时锁保护。
    var active: Int64 = 0
    // queued：当前作用域占用的排队名额，由运行时锁保护。
    var queued: Int64 = 0
    /**
     * 固定批次所属任务及服务端并发上限，运行与等待计数初始为零。
     * @param jobId 服务端任务标识，使用 64 位整数保持精度。
     * @param parallelism 批次首次接收时确定的服务端并发上限。
     */
    init(jobId: Int64, parallelism: Int64) {
        this.jobId = jobId
        this.parallelism = parallelism
    }
}

/**
 * 管理三级并发名额及有界队列。全部方法须在运行时锁内调用，按接收顺序选择可运行任务。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class TaskScheduler {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config: ClientConfig
    // active：当前作用域实际占用的执行名额，由运行时锁保护。
    var active: Int64 = 0
    // jobs：按任务标识保存的运行及排队名额统计。
    private let jobs = HashMap<Int64, JobSlots>()
    // batches：按批次标识保存的归属、并发和名额统计。
    private let batches = HashMap<Int64, BatchSlots>()
    // queue：按接收顺序存放、在运行时锁内访问的等待队列。
    private let queue = ArrayList<TaskExecution>()

    /**
     * 保存运行时配置，初始化任务、批次统计及等待队列。
     * @param config 客户端配置，构造客户端时复制为独立快照。
     */
    init(config: ClientConfig) {
        this.config = config
    }
    /** 已接收且仍在等待执行的数量。 */
    prop queued: Int64 {
        get() {
            queue.size
        }
    }

    /**
     * 校验批次归属及并发一致性，有名额时立即预留，否则在容量预算内排队。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     * @return true 表示已预留名额可立即执行；false 表示已进入等待队列。
     * @throws IllegalArgumentException 同批次的任务归属或并行度不一致。
     * @throws IllegalStateException 等待队列已达到容量预算。
     */
    func admit(task: TaskExecution): Bool {
        // request：当前任务记录所持有的调度请求。
        let request = task.request
        // job：当前 jobId 的运行及等待名额统计。
        let job = jobs.get(request.jobId) ?? JobSlots()
        // batch：当前批次的归属、并发上限及名额统计。
        let batch = match (batches.get(request.taskBatchId)) {
            // existing：同一在途批次已经固定的归属和并行度。
            case Some(existing) => existing
            case None => BatchSlots(request.jobId, request.parallelNum)
        }
        if (batch.jobId != request.jobId || batch.parallelism != request.parallelNum) {
            throw IllegalArgumentException("Conflicting batch identity or parallelism")
        }
        // ready：是否已经预留名额并可立即启动业务函数。
        let ready = canRun(job, batch)
        if (!ready && (queue.size >= config.maxQueuedTasks || job.queued >= config.maxQueuedTasksPerJob)) {
            throw IllegalStateException("Task waiting queue capacity reached")
        }
        jobs[request.jobId] = job
        batches[request.taskBatchId] = batch
        if (ready) {
            reserve(task, job, batch)
        } else {
            queue.add(task)
            job.queued++
            batch.queued++
        }
        return ready
    }

    /**
     * 仅在任务实际占用名额时回收三级计数，避免重复释放。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     */
    func release(task: TaskExecution): Unit {
        if (!task.running) {
            return
        }
        task.running = false
        active--
        // job：当前 jobId 的运行及等待名额统计。
        let job = jobs[task.request.jobId]
        // batch：当前批次的归属、并发上限及名额统计。
        let batch = batches[task.request.taskBatchId]
        job.active--
        batch.active--
        removeIdle(task.request.jobId, task.request.taskBatchId, job, batch)
    }

    /**
     * 按去重键移除未执行任务，同时回收任务及批次排队计数。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     * @return 找到并移除等待任务时返回 true，否则返回 false。
     */
    func cancelQueued(task: TaskExecution): Bool {
        // index：等待队列当前扫描位置，移除元素后不递增。
        for (index in 0..queue.size) {
            if (queue[index].request.key == task.request.key) {
                queue.remove(at: index)
                // job：当前 jobId 的运行及等待名额统计。
                let job = jobs[task.request.jobId]
                // batch：当前批次的归属、并发上限及名额统计。
                let batch = batches[task.request.taskBatchId]
                job.queued--
                batch.queued--
                removeIdle(task.request.jobId, task.request.taskBatchId, job, batch)
                return true
            }
        }
        return false
    }

    /**
     * 按到达顺序选择具备全部名额的任务，受限批次不阻塞后续可执行任务。
     */
    func readyTasks(): Array<TaskExecution> {
        // selected：已取得执行名额、待在锁外启动的任务集合。
        let selected = ArrayList<TaskExecution>()
        // index：等待队列当前扫描位置，移除元素后不递增。
        var index: Int64 = 0
        while (index < queue.size && active < config.maxConcurrentTasks) {
            // task：当前执行记录，持有请求、上下文及结果投递状态。
            let task = queue[index]
            // job：当前 jobId 的运行及等待名额统计。
            let job = jobs[task.request.jobId]
            // batch：当前批次的归属、并发上限及名额统计。
            let batch = batches[task.request.taskBatchId]
            if (task.terminal.load()) {
                index++
                continue
            }
            if (!canRun(job, batch)) {
                index++
                continue
            }
            queue.remove(at: index)
            job.queued--
            batch.queued--
            reserve(task, job, batch)
            selected.add(task)
        }
        return selected.toArray()
    }

    /**
     * 检查实例、任务及批次是否同时具备可用执行名额。
     * @param job 当前 jobId 的运行及等待名额统计。
     * @param batch 当前批次的归属、并发上限及名额统计。
     */
    private func canRun(job: JobSlots, batch: BatchSlots): Bool {
        return active < config.maxConcurrentTasks && job.active < config.maxConcurrentPerJob && batch.active < min(
            config.maxConcurrentPerBatch, batch.parallelism)
    }
    /**
     * 同时预留三级并发名额，并标记任务实际占用执行槽位。
     * @param task 当前执行记录，持有请求、上下文及结果投递状态。
     * @param job 当前 jobId 的运行及等待名额统计。
     * @param batch 当前批次的归属、并发上限及名额统计。
     */
    private func reserve(task: TaskExecution, job: JobSlots, batch: BatchSlots): Unit {
        task.running = true
        active++
        job.active++
        batch.active++
    }
    /**
     * 删除没有执行和排队记录的任务或批次名额统计。
     * @param jobId 服务端任务标识，使用 64 位整数保持精度。
     * @param batchId 当前操作的任务批次标识。
     * @param job 当前 jobId 的运行及等待名额统计。
     * @param batch 当前批次的归属、并发上限及名额统计。
     */
    private func removeIdle(jobId: Int64, batchId: Int64, job: JobSlots, batch: BatchSlots): Unit {
        if (job.active == 0 && job.queued == 0) {
            jobs.remove(jobId)
        }
        if (batch.active == 0 && batch.queued == 0) {
            batches.remove(batchId)
        }
    }
}
