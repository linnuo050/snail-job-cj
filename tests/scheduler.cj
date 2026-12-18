package snailjob

import std.sync.AtomicInt64

/**
 * 验证名额分配、等待顺序、批次约束及无队列模式。
 */
func schedulerChecks(): Unit {
    // config：客户端配置，构造客户端时复制为独立快照。
    let config = ClientConfig()
    config.maxConcurrentTasks = 3
    config.maxConcurrentPerJob = 2
    config.maxConcurrentPerBatch = 2
    config.maxQueuedTasks = 2
    config.maxQueuedTasksPerJob = 1
    // scheduler：在运行时锁内管理名额与队列的调度器。
    let scheduler = TaskScheduler(config)
    // first：本用例首先提交的任务执行记录。
    let first = schedulerTask(1, 1, 11)
    // second：本用例第二个提交的任务执行记录。
    let second = schedulerTask(2, 1, 11)
    // third：本用例第三个提交的任务执行记录。
    let third = schedulerTask(3, 1, 12)
    // other：右侧对象中与当前字段对应的待比较值。
    let other = schedulerTask(4, 2, 21)
    check(scheduler.admit(first), "first batch task starts immediately")
    check(!scheduler.admit(second) && scheduler.queued == 1, "server parallelNum limits batch execution")
    check(scheduler.admit(third), "another batch of the same job uses its second job slot")
    check(scheduler.admit(other) && scheduler.active == 3, "another job progresses while the first job has queued work")
    check(
        rejects(
            {
                =>
                    scheduler.admit(schedulerTask(5, 1, 13))
                    ()
            }
        ),
        "per-job queue budget rejects excess work"
    )
    check(!scheduler.admit(schedulerTask(6, 2, 22)), "global queue accepts work from another job")
    check(
        rejects(
            {
                =>
                    scheduler.admit(schedulerTask(7, 3, 31))
                    ()
            }
        ),
        "global waiting queue is bounded"
    )
    check(
        rejects(
            {
                =>
                    scheduler.admit(schedulerTask(8, 1, 11, parallel: 2))
                    ()
            }
        ),
        "batch parallelism cannot change while tasks are in flight"
    )
    scheduler.release(first)
    // ready：是否已经预留名额并可立即启动业务函数。
    let ready = scheduler.readyTasks()
    check(ready.size == 1 && ready[0].request.taskId == 2, "eligible queued tasks start in arrival order")
    check(scheduler.cancelQueued(schedulerTask(6, 2, 22)) && scheduler.queued == 0,
        "queued cancellation releases queue accounting")
    scheduler.release(second)
    scheduler.release(third)
    scheduler.release(other)
    check(scheduler.active == 0 && scheduler.queued == 0, "scheduler releases all active and waiting slots")
    check(scheduler.admit(schedulerTask(9, 1, 11, parallel: 2)), "idle batch accounting is removed")

    // noQueue：将等待队列容量设为零的测试配置。
    let noQueue = ClientConfig()
    noQueue.maxConcurrentTasks = 1
    noQueue.maxQueuedTasks = 0
    // direct：关闭等待队列后验证立即执行路径的调度器。
    let direct = TaskScheduler(noQueue)
    check(direct.admit(schedulerTask(10, 1, 1)), "zero queue budget still permits immediate execution")
    check(
        rejects(
            {
                =>
                    direct.admit(schedulerTask(11, 2, 2))
                    ()
            }
        ),
        "zero queue budget rejects waiting work"
    )
    // value：当前待处理、编码或比较的字段值。
    for (value in [-1, 0]) {
        // invalid：故意构造的非法配置或调度参数。
        let invalid = ClientConfig()
        invalid.maxConcurrentPerJob = value
        check(rejects({=> invalid.validate()}), "reject invalid per-job concurrency")
    }
    // invalid：故意构造的非法配置或调度参数。
    let invalid = ClientConfig()
    invalid.maxQueuedTasks = -1
    check(rejects({=> invalid.validate()}), "reject negative queue capacity")
    // original：复制前的原始配置，用于验证快照隔离。
    let original = ClientConfig()
    // sinkCalls：自定义日志回调被调用的累计次数。
    let sinkCalls = AtomicInt64(0)
    original.maxConcurrentPerJob = 3
    original.metricsSink = Some(
        {
            _ =>
                sinkCalls.fetchAdd(1)
                ()
        }
    )
    // copy：复制配置或模型得到的独立副本。
    let copy = original.snapshot()
    original.maxConcurrentPerJob = 1
    check(copy.maxConcurrentPerJob == 3 && copy.metricsSink.isSome(), "scheduling and monitoring options are copied")
}
