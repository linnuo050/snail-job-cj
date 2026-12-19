package snailjob

import std.sync.Mutex
import std.time.DateTime

/**
 * 保护生命周期及通信健康，不执行网络或磁盘 I/O，不持有任务运行时锁。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ClientLifecycle {
    // config：用于心跳新鲜度和基本容量判断的配置快照。
    private let config: ClientConfig
    // mutex：仅保护生命周期和本类的轻量状态。
    private let mutex = Mutex()
    // phase：当前生命周期。
    private var phase = ClientState.Created
    // listener：监听是否已绑定且没有退出。
    private var listener = false
    // communication：最近一次完整心跳和执行器同步是否成功。
    private var communication = false
    // lastHeartbeat：最近一次完整同步成功的 Unix 毫秒时间。
    private var lastHeartbeat: Int64 = 0
    // failed：发生不可恢复故障后，在关闭完成时仍保留 Failed 状态。
    private var failed = false

    /**
     * 保存生命周期判断使用的配置，不创建后台资源。
     * @param config 已校验的客户端配置快照。
     */
    init(config: ClientConfig) {
        this.config = config
    }

    /** 标记已经占用唯一启动机会。 */
    func beginStart(): Unit {
        synchronized(mutex) {
            phase = ClientState.Starting
        }
    }

    /** 标记监听端口已绑定。 */
    func listenerBound(): Unit {
        synchronized(mutex) {
            listener = true
        }
    }

    /** 标记完整心跳及执行器同步成功，暂停状态不会因此解除。 */
    func registered(): Unit {
        synchronized(mutex) {
            communication = true
            lastHeartbeat = DateTime.now().toUnixTimeStamp().toMilliseconds()
        }
    }

    /** 标记通信暂时失效，仍允许在途任务执行及后续重连。 */
    func communicationFailed(): Unit {
        synchronized(mutex) {
            communication = false
        }
    }

    /**
     * 启动阶段全部完成后进入运行态。
     * @throws IllegalStateException 监听、注册或生命周期已不允许启动。
     */
    func started(): Unit {
        synchronized(mutex) {
            if (phase != ClientState.Starting || !listener || !communication) {
                throw IllegalStateException("Client startup no longer ready")
            }
            phase = ClientState.Running
        }
    }

    /** 监听意外退出时标记致命故障，正常关闭不记为失败。 */
    func listenerEnded(): Unit {
        synchronized(mutex) {
            listener = false
            if (phase != ClientState.Closing && phase != ClientState.Closed) {
                failed = true
                communication = false
                phase = ClientState.Failed
            }
        }
    }

    /** 标记启动或关闭遇到不可恢复异常。 */
    func fail(): Unit {
        synchronized(mutex) {
            failed = true
            communication = false
            phase = ClientState.Failed
        }
    }

    /**
     * 主动暂停新的业务接收，不影响运行中及已排队任务。
     * @throws IllegalStateException 客户端尚未运行、已失败或正在关闭。
     */
    func pause(): Unit {
        synchronized(mutex) {
            requireOperational()
            phase = ClientState.Paused
        }
    }

    /**
     * 解除主动暂停；通信或存储未恢复时，健康接口仍保持未就绪。
     * @throws IllegalStateException 客户端尚未运行、已失败或正在关闭。
     */
    func resume(): Unit {
        synchronized(mutex) {
            requireOperational()
            phase = ClientState.Running
        }
    }

    /** 开始资源回收，立即从就绪状态移出。 */
    func beginClose(): Unit {
        synchronized(mutex) {
            phase = ClientState.Closing
        }
    }

    /** 完成资源回收，保留此前的致命失败信息。 */
    func closed(): Unit {
        synchronized(mutex) {
            listener = false
            communication = false
            phase = if (failed) {
                ClientState.Failed
            } else {
                ClientState.Closed
            }
        }
    }

    /** 读取监听存活状态，心跳线程不需要扫描任务指标。 */
    func listenerHealthy(): Bool {
        synchronized(mutex) {
            return listener
        }
    }

    /** 判断是否仍处于主动暂停，用于排空等待中的并发恢复或关闭检测。 */
    func paused(): Bool {
        synchronized(mutex) {
            return phase == ClientState.Paused
        }
    }

    /** 只检查轻量通信和生命周期门禁，实际接收还需存储及调度预算校验。 */
    func admissionAllowed(): Bool {
        synchronized(mutex) {
            // control：先采样通信新鲜度，再组合接收条件。
            let control = controlHealthy()
            return phase == ClientState.Running && listener && control
        }
    }

    /**
     * 组合生命周期与运行指标，生成无网络及磁盘 I/O 的健康快照。
     * @param metrics 当前运行指标。
     * @param store 供读取原子健康和容量状态的结果存储。
     * @param recovered 本次启动恢复的终态记录数。
     * @param pendingPersistence 尚未成功提交存储的终态记录数。
     */
    func health(metrics: ClientMetrics, store: ResultStore, recovered: Int64, pendingPersistence: Int64): ClientHealth {
        synchronized(mutex) {
            // control：通信状态与新鲜度共同决定的健康标记。
            let control = controlHealthy()
            // capacity：不针对具体 jobId 的基本接收预算。
            let capacity = metrics.retainedTasks < config.maxRetainedTasks && store.hasCapacity() && (metrics
                .activeTasks < config.maxConcurrentTasks || metrics.queuedTasks < config.maxQueuedTasks)
            // reason：固定诊断码，按生命周期和基础依赖依次判断。
            let reason = readinessReason(control, store.healthy(), capacity)
            // live：启动过程或监听仍存活的工作实例。
            let live = phase == ClientState.Starting || ((phase == ClientState.Running || phase == ClientState.Paused) &&
                listener)
            return ClientHealth(phase, live, reason, listener, control, store.enabled, store.healthy(),
                pendingPersistence, recovered, lastHeartbeat, metrics)
        }
    }

    /**
     * 计算固定就绪诊断码；调用方持有本类锁。
     * @param control 通信是否健康。
     * @param storage 存储是否健康。
     * @param capacity 基本容量是否充足。
     */
    private func readinessReason(control: Bool, storage: Bool, capacity: Bool): String {
        if (phase != ClientState.Running) {
            return phase.name()
        }
        if (!listener) {
            return "listener_unavailable"
        }
        if (!control) {
            return "registration_unavailable"
        }
        if (!storage) {
            return "result_store_unavailable"
        }
        if (!capacity) {
            return "capacity_exhausted"
        }
        return "ready"
    }

    /** 根据最近一次成功同步时间判断心跳线程失联；调用方持有本类锁。 */
    private func controlHealthy(): Bool {
        // age：自最近一次完整同步成功以来的毫秒数。
        let age = DateTime.now().toUnixTimeStamp().toMilliseconds() - lastHeartbeat
        // allowed：心跳周期及有限通信等待共同构成的新鲜度秒数。
        let allowed = config.heartbeatSeconds * HEALTH_HEARTBEAT_INTERVALS +
            min(config.rpcTimeoutSeconds, MAX_HEALTH_RPC_ALLOWANCE_SECONDS) * HEALTH_CONTROL_RPC_COUNT
        return communication && lastHeartbeat > 0 && age >= 0 && age / MILLISECONDS_PER_SECOND <= allowed
    }

    /**
     * 验证手动暂停或恢复适用于当前生命周期；调用方持有本类锁。
     * @throws IllegalStateException 当前不是运行或暂停状态。
     */
    private func requireOperational(): Unit {
        if (phase != ClientState.Running && phase != ClientState.Paused) {
            throw IllegalStateException("Client is not running")
        }
    }
}
