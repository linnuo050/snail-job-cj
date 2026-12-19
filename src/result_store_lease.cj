package snailjob

import std.env.getProcessId
import std.fs.{exists, removeIfExists}
import std.process.{ProcessException, findProcess}
import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonObject, JsonString}

/**
 * 进程占用记录；回调端口保证启动竞争串行，PID 和启动时间防止监听意外丢失后双写。
 * 仅用于本机专用目录，不支持跨主机或跨进程命名空间共享目录。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ResultStoreLease {
    // directory：结果存储已经规范化的目录。
    private let directory: String
    // identity：本写入者的进程及会话标识，不包含业务凭据。
    private let identity: JsonObject
    // owned：仅成功提交本会话占用记录后设置。
    private var owned = false

    /**
     * 取得当前进程的可靠启动时间，不能识别时拒绝开启存储。
     * @param directory 已校验的专用结果目录。
     * @throws Exception 无法确定当前进程的启动时间。
     */
    init(directory: String) {
        this.directory = directory
        // started：区分进程编号复用的操作系统启动时间。
        let started = findProcess(getProcessId()).startTime.toUnixTimeStamp().toMilliseconds()
        if (started <= 0) {
            throw IllegalStateException("Cannot identify result store writer process")
        }
        identity = jsonObject(
            [("pid", JsonInt(getProcessId())), ("started", JsonInt(started)),
                ("session", JsonString(DateTime.now().toUnixTimeStamp().toNanoseconds().toString()))])
    }

    /**
     * 在回调端口已经独占的前提下取得目录占用，存活的旧写入者不会被抢占。
     * @throws Exception 旧写入者仍存活、占用记录损坏或新记录无法提交。
     */
    func acquire(): Unit {
        // path：本目录唯一的进程占用文件。
        let path = directory + "/" + RESULT_STORE_LEASE
        if (exists(path)) {
            // previous：经过格式和完整性校验的上一个写入者标识。
            let previous = decodeStoredJson(readResultFile(path, MAX_STORE_IDENTITY_BYTES))
            if (ownerAlive(previous)) {
                throw IllegalStateException("Result store still has a live writer")
            }
            removeIfExists(path)
        }
        publishResultFile(directory, path, encodeStoredJson(identity))
        owned = true
    }

    /**
     * 停止本会话文件操作后释放占用；不会删除其他会话的记录。
     * @throws Exception 占用文件被替换、损坏或无法删除。
     */
    func release(): Unit {
        if (!owned) {
            return
        }
        // path：需要与本会话标识核对的占用文件。
        let path = directory + "/" + RESULT_STORE_LEASE
        if (exists(path)) {
            if (!sameJson(decodeStoredJson(readResultFile(path, MAX_STORE_IDENTITY_BYTES)), identity)) {
                throw IllegalStateException("Result store writer identity changed")
            }
            removeIfExists(path)
        }
        owned = false
    }

    /**
     * 通过本机标准进程 API 识别旧写入者，启动时间未知但进程存活时保持占用。
     * @param previous 已校验格式的旧占用记录。
     * @throws IllegalArgumentException 占用记录的进程或启动时间非法。
     */
    private func ownerAlive(previous: JsonObject): Bool {
        // pid：上一个写入者的进程编号。
        let pid = numberField(previous, "pid")
        // started：上一个写入者的操作系统启动时间。
        let started = numberField(previous, "started")
        if (pid <= 0 || pid > MAX_STORE_WRITER_PID || started <= 0) {
            throw IllegalArgumentException("Invalid result store writer identity")
        }
        try {
            // process：与已有进程编号绑定的本机进程。
            let process = findProcess(pid)
            // actual：用于识别进程编号复用的当前启动时间。
            let actual = process.startTime.toUnixTimeStamp().toMilliseconds()
            return process.isAlive() && (actual <= 0 || actual == started)
        } catch (_: ProcessException) {
            // 标准库在进程已不存在时拒绝绑定，已独占回调端口的实例可恢复旧记录。
            return false
        }
    }
}
