package snailjob

import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonObject}

/**
 * 已完成任务的不可变存储记录；恢复只生成终态记录，不启动业务函数。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class StoredResult {
    // request：生成结果时的原始调度身份和业务参数。
    let request: DispatchRequest
    // report：已冻结的服务端结果报文。
    let report: JsonObject
    // finishedAtMillis：首次进入终态的 Unix 毫秒时间。
    let finishedAtMillis: Int64
    // acknowledged：目录中的确认标记是否完整有效。
    let acknowledged: Bool

    /**
     * 保存一条已经完成的结果及其确认状态。
     * @param request 原始调度请求。
     * @param report 已冻结的服务端结果报文。
     * @param finishedAtMillis 进入终态的时间。
     * @param acknowledged 是否已经得到服务端确认。
     */
    init(request: DispatchRequest, report: JsonObject, finishedAtMillis: Int64, acknowledged!: Bool = false) {
        this.request = request
        this.report = report
        this.finishedAtMillis = finishedAtMillis
        this.acknowledged = acknowledged
    }

    /**
     * 编码原始调度、终态结果和完成时间；确认状态单独写入确认文件。
     */
    func toJson(): JsonObject {
        return jsonObject([("request", request.raw), ("report", report), ("finishedAtMillis", JsonInt(finishedAtMillis))])
    }

    /**
     * 解码并校验存储记录，避免错误身份或非终态结果进入恢复队列。
     * @param value 已校验文件头和校验和的 JSON 对象。
     * @param acknowledged 对应确认文件的验证结果。
     * @throws IllegalArgumentException 任务身份、终态、业务结果或完成时间不合法。
     */
    static func decode(value: JsonObject, acknowledged: Bool): StoredResult {
        // request：从存储记录恢复并重新校验的调度请求。
        let request = DispatchRequest(
            objectValue(value.get("request") ?? throw IllegalArgumentException("Missing stored request")))
        // report：需要与原始请求交叉校验的结果报文。
        let report = objectValue(value.get("report") ?? throw IllegalArgumentException("Missing stored report"))
        // finished：原始完成时间，不因重启重新计时。
        let finished = numberField(value, "finishedAtMillis")
        // status：待恢复记录的任务终态。
        let status = numberField(report, "taskStatus")
        if (numberField(report, "jobId") != request.jobId || numberField(report, "taskBatchId") != request.taskBatchId ||
            numberField(report, "taskId") != request.taskId || numberField(report, "taskType") != request.taskType ||
            textField(report, "groupName") != textField(request.raw, "groupName") || numberField(report, "retryScene") !=
            numberField(request.raw, "retryScene") || status < TASK_STATUS_SUCCESS || status > TASK_STATUS_STOPPED) {
            throw IllegalArgumentException("Stored task identity or terminal status mismatch")
        }
        // result：结果报文中的业务执行返回值。
        let result = objectValue(
            report.get("executeResult") ?? throw IllegalArgumentException("Missing stored execution result"))
        if (numberField(result, "status") != (if (status == TASK_STATUS_SUCCESS) {
            EXECUTE_RESULT_SUCCESS
        } else {
            EXECUTE_RESULT_FAILURE
        }) || finished <= 0 || finished > DateTime.now().toUnixTimeStamp().toMilliseconds() +
            MAX_STORE_FUTURE_MILLISECONDS) {
            throw IllegalArgumentException("Invalid stored execution result or completion time")
        }
        return StoredResult(request, report, finished, acknowledged: acknowledged)
    }
}
