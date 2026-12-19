package snailjob

import stdx.encoding.json.{JsonBool, JsonInt, JsonString, JsonValue}

/**
 * 不可变健康快照；生命周期、就绪、通信、存储和排空状态分别表达。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public class ClientHealth {
    // state：采样时的客户端生命周期。
    public let state: ClientState
    // isLive：客户端处于启动或可继续运行阶段，监听致命故障时为 false。
    public let isLive: Bool
    // isReady：当前允许接收新任务且具备基本通信、存储和容量条件。
    public let isReady: Bool
    // isPaused：应用主动暂停接收新任务，已接收任务继续执行。
    public let isPaused: Bool
    // isDrained：运行、排队、待确认结果及远程日志均已排空。
    public let isDrained: Bool
    // listenerHealthy：回调监听已经绑定且未退出。
    public let listenerHealthy: Bool
    // controlPlaneHealthy：最近注册和心跳成功且没有超出新鲜度窗口。
    public let controlPlaneHealthy: Bool
    // resultStoreEnabled：是否显式启用了结果持久化。
    public let resultStoreEnabled: Bool
    // resultStoreHealthy：未启用存储，或存储已打开且没有未恢复的文件操作故障。
    public let resultStoreHealthy: Bool
    // pendingPersistence：已有内存终态、尚未成功提交结果文件的记录数。
    public let pendingPersistence: Int64
    // recoveredResults：本次启动恢复的终态记录数，包含保留期内已确认记录。
    public let recoveredResults: Int64
    // lastHeartbeatMillis：最近完整心跳及执行器同步成功的 Unix 毫秒时间。
    public let lastHeartbeatMillis: Int64
    // reason：就绪或不就绪的固定诊断码，不含凭据与任务参数。
    public let reason: String
    // metrics：与健康状态一同采样的现有运行指标。
    public let metrics: ClientMetrics

    /**
     * 保存只读健康数据，构造只由 SDK 内部采样入口调用。
     * @param state 客户端生命周期。
     * @param isLive 是否可继续运行。
     * @param reason 固定就绪诊断码，ready 表示可以接收新任务。
     * @param listenerHealthy 回调监听状态。
     * @param controlPlaneHealthy 心跳及注册的新鲜度状态。
     * @param resultStoreEnabled 是否启用持久化。
     * @param resultStoreHealthy 存储是否可用。
     * @param pendingPersistence 尚未完成持久化的终态数。
     * @param recoveredResults 本次启动恢复的终态数。
     * @param lastHeartbeatMillis 最近一次成功同步时间。
     * @param metrics 采样得到的现有运行指标。
     */
    init(state: ClientState, isLive: Bool, reason: String, listenerHealthy: Bool, controlPlaneHealthy: Bool,
        resultStoreEnabled: Bool, resultStoreHealthy: Bool, pendingPersistence: Int64, recoveredResults: Int64,
        lastHeartbeatMillis: Int64, metrics: ClientMetrics) {
        this.state = state
        this.isLive = isLive
        this.reason = reason
        this.listenerHealthy = listenerHealthy
        this.controlPlaneHealthy = controlPlaneHealthy
        this.resultStoreEnabled = resultStoreEnabled
        this.resultStoreHealthy = resultStoreHealthy
        this.pendingPersistence = pendingPersistence
        this.recoveredResults = recoveredResults
        this.lastHeartbeatMillis = lastHeartbeatMillis
        this.metrics = metrics
        isReady = reason == "ready"
        isPaused = state == ClientState.Paused
        isDrained = metrics.activeTasks == 0 && metrics.queuedTasks == 0 && metrics.pendingResults == 0 &&
            metrics.bufferedLogs == 0 && pendingPersistence == 0
    }

    /** 将健康状态及现有指标导出为 JSON，业务应用自行决定探针的 HTTP 状态码。 */
    public func toJsonString(): String {
        return jsonObject(
            [("state", JsonString(state.name())), ("isLive", JsonBool(isLive)), ("isReady", JsonBool(isReady)),
                ("isPaused", JsonBool(isPaused)), ("isDrained", JsonBool(isDrained)),
                ("listenerHealthy", JsonBool(listenerHealthy)), ("controlPlaneHealthy", JsonBool(controlPlaneHealthy)),
                ("resultStoreEnabled", JsonBool(resultStoreEnabled)),
                ("resultStoreHealthy", JsonBool(resultStoreHealthy)), ("pendingPersistence", JsonInt(pendingPersistence)),
                ("recoveredResults", JsonInt(recoveredResults)), ("lastHeartbeatMillis", JsonInt(lastHeartbeatMillis)),
                ("reason", JsonString(reason)), ("metrics", JsonValue.fromStr(metrics.toJsonString()))]).toJsonString()
    }
}
