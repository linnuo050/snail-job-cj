package snailjob

import std.collection.{ArrayList, HashMap, HashSet}
import std.fs.{Directory, FileInfo, canonicalize, exists, removeIfExists}
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonObject, JsonString}

/**
 * 本地不可变结果文件及确认标记；仅在客户端持有绑定身份对应的回调端口时打开。
 * 所有文件操作串行化，健康查询使用原子快照，不等待磁盘操作。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ResultStore {
    // config：构造客户端时复制的配置快照。
    private let config: ClientConfig
    // enabled：非空目录显式启用持久化，空目录沿用内存模式。
    let enabled: Bool
    // mutex：保护文件操作、记录索引及空间预留。
    private let mutex = Mutex()
    // opened：目录已完成身份及记录校验，允许读写。
    private let opened = AtomicBool(false)
    // attempted：存储实例只允许打开一次，重试启动须新建客户端。
    private let attempted = AtomicBool(false)
    // faults：当前尚未恢复的存储操作故障数量。
    private let faults = AtomicInt64(0)
    // remaining：扣除记录和预留后剩余的字节预算。
    private let remaining = AtomicInt64(0)
    // available：扣除记录和预留后剩余的记录预算。
    private let available = AtomicInt64(0)
    // lease：在本存储允许文件操作期间持有的进程占用记录。
    private var lease: ?ResultStoreLease = None
    // sizes：已提交记录及其确认文件预留的字节数。
    private let sizes = HashMap<String, Int64>()
    // reservations：已接收但尚未持久化终态的最坏情况预留。
    private let reservations = HashMap<String, Int64>()
    // failures：按操作和任务键记录未恢复故障，成功操作只清除自身故障。
    private let failures = HashSet<String>()
    // directory：打开后规范化的专用本地目录。
    private var directory = ""
    // clientId：目录中持久保留的客户端实例标识，恢复时沿用原身份。
    private var clientId = ""
    // used：已提交记录和确认标记预留占用的字节数。
    private var used: Int64 = 0
    // reserved：全部在途任务持有的字节预留。
    private var reserved: Int64 = 0

    /**
     * 保存存储配置，构造时不创建目录或打开文件。
     * @param config 已校验的客户端配置快照。
     */
    init(config: ClientConfig) {
        this.config = config
        enabled = !config.resultStoreDirectory.isEmpty()
    }

    /**
     * 在回调监听独占后校验目录身份，恢复尚在保留期内的终态记录。
     * @param candidateHostId 首次创建目录时采用的客户端实例标识。
     * @throws Exception 目录不可用、身份不匹配、记录损坏或超出恢复预算。
     */
    func open(candidateHostId!: String = ""): Array<StoredResult> {
        if (!enabled) {
            return []
        }
        synchronized(mutex) {
            if (!attempted.compareAndSwap(false, true)) {
                throw IllegalStateException("Result store can only open once")
            }
            if (!exists(config.resultStoreDirectory)) {
                Directory.create(config.resultStoreDirectory, recursive: true)
            }
            if (FileInfo(config.resultStoreDirectory).isSymbolicLink()) {
                throw IllegalArgumentException("Result store directory must not be a symbolic link")
            }
            directory = canonicalize(config.resultStoreDirectory).toString()
            // names：已经验证为本存储管理文件的平级文件名。
            let names = scanNames()
            validateIdentity(names, candidateHostId)
            // owner：本次打开独占的进程会话，异常退出后的存活进程不会被抢占。
            let owner = ResultStoreLease(directory)
            owner.acquire()
            lease = owner
            // restored：只包含完整终态、不会重新执行业务的恢复记录。
            let restored = ArrayList<StoredResult>()
            for (name in names) {
                if (name.endsWith(".result")) {
                    loadRecord(name, restored)
                }
            }
            cleanupInterruptedFiles(names)
            updateBudget()
            opened.store(true)
            return restored.toArray()
        }
    }

    /**
     * 在新任务接收前预留最大结果空间；预算不足不会淘汰旧记录。
     * @param request 待接收的调度请求。
     * @throws IllegalStateException 存储不可写、记录已存在或容量预算不足。
     */
    func reserve(request: DispatchRequest): Unit {
        if (!enabled) {
            return
        }
        // estimate：原始请求、最大结果报文及固定元数据的预留。
        let estimate = request.raw.toJsonString().size + MAX_RESULT_BYTES + STORE_RECORD_OVERHEAD_BYTES +
            MAX_STORE_ACK_BYTES
        synchronized(mutex) {
            requireOpen()
            if (!failures.isEmpty() || sizes.contains(request.key) || reservations.contains(request.key) ||
                sizes.size + reservations.size >= config.maxRetainedTasks || estimate >
                config.maxResultStoreBytes - used - reserved) {
                throw IllegalStateException("Result store is unavailable or capacity reached")
            }
            reservations[request.key] = estimate
            reserved += estimate
            updateBudget()
        }
    }

    /**
     * 接收失败时释放尚未提交的预留，不删除已完成结果。
     * @param key 调度请求的去重键。
     */
    func releaseReservation(key: String): Unit {
        if (!enabled) {
            return
        }
        synchronized(mutex) {
            releaseReserved(key)
            updateBudget()
        }
    }

    /**
     * 原子发布终态记录；只有发布完成后才允许该结果上传。
     * @param record 已冻结的终态结果。
     * @throws Exception 存储已关闭、预算不足或写入失败。
     */
    func save(record: StoredResult): Unit {
        if (!enabled) {
            return
        }
        synchronized(mutex) {
            requireOpen()
            // operation：本任务写入故障的独立恢复键。
            let operation = "write:${record.request.key}"
            try {
                // bytes：同时用于大小检查和不可变文件发布的内容。
                let bytes = encodeStoredJson(record.toJson())
                // charge：正文和确认标记的最坏情况占用。
                let charge = bytes.size + MAX_STORE_ACK_BYTES
                if (!sizes.contains(record.request.key) && charge > config.maxResultStoreBytes - used - reserved + (reservations
                    .get(record.request.key) ?? 0)) {
                    throw IllegalStateException("Result store byte budget reached")
                }
                publishJson(recordPath(record.request.key), record.toJson(), bytes)
                if (!sizes.contains(record.request.key)) {
                    sizes[record.request.key] = charge
                    used += charge
                }
                releaseReserved(record.request.key)
                clearFailure(operation)
                updateBudget()
            } catch (error: Exception) {
                // error：记录尚未获准上传，调用方保留内存候选并重试。
                markFailure(operation)
                throw error
            }
        }
    }

    /**
     * 服务端明确确认后写入确认文件，失败时保留未确认状态以便重复补报。
     * @param key 已提交记录的去重键。
     * @throws Exception 确认记录缺失、确认标记冲突或文件写入失败。
     */
    func acknowledge(key: String): Unit {
        if (!enabled) {
            return
        }
        synchronized(mutex) {
            requireOpen()
            // operation：本任务确认标记的独立恢复键。
            let operation = "ack:${key}"
            try {
                if (!sizes.contains(key)) {
                    throw IllegalStateException("Cannot acknowledge an unstored result")
                }
                // value：与不可变结果键绑定的确认标记。
                let value = "${RESULT_ACK_MAGIC}${key}"
                // path：确认标记在本目录中的固定路径。
                let path = ackPath(key)
                if (exists(path)) {
                    if (String.fromUtf8(readResultFile(path, MAX_STORE_ACK_BYTES)) != value) {
                        throw IllegalStateException("Conflicting result acknowledgement")
                    }
                } else {
                    publishResultFile(directory, path, value.toArray())
                }
                clearFailure(operation)
            } catch (error: Exception) {
                // error：确认标记未提交，恢复或下次重试仍会补报相同结果。
                markFailure(operation)
                throw error
            }
        }
    }

    /**
     * 清理已确认、业务退出且超过保留期的记录；调用方先完成条件检查。
     * @param key 允许清理的记录去重键。
     * @throws Exception 文件删除失败；调用方应保留内存记录并继续重试。
     */
    func removeConfirmed(key: String): Unit {
        if (!enabled) {
            return
        }
        synchronized(mutex) {
            requireOpen()
            // operation：清理故障的独立恢复键。
            let operation = "remove:${key}"
            try {
                if (sizes.contains(key)) {
                    requireAcknowledged(key)
                }
                removeIfExists(recordPath(key))
                removeIfExists(ackPath(key))
                if (let Some(size) <- sizes.get(key)) {
                    used -= size
                    sizes.remove(key)
                }
                clearFailure(operation)
                updateBudget()
            } catch (error: Exception) {
                // error：不提前从内存保留表移除此记录。
                markFailure(operation)
                throw error
            }
        }
    }

    /** 取得目录保留的实例标识，只在打开完成后、首次通信前调用。 */
    func restoredHostId(): String {
        return clientId
    }

    /** 关闭写入入口；调用方须在补报线程结束后、释放回调监听前调用。 */
    func close(): Unit {
        synchronized(mutex) {
            opened.store(false)
            lease?.release()
        }
    }

    /** 无磁盘 I/O 地读取存储是否完成初始化且没有未恢复故障。 */
    func healthy(): Bool {
        return !enabled || (opened.load() && faults.load() == 0)
    }

    /** 估算是否还能接收一条最小请求；实际接收仍按原始请求大小预留。 */
    func hasCapacity(): Bool {
        return !enabled || (remaining.load() >= MAX_RESULT_BYTES + STORE_RECORD_OVERHEAD_BYTES + MAX_STORE_ACK_BYTES &&
            available.load() > 0)
    }

    /**
     * 流式扫描本目录并拒绝软链接、子目录、未知文件及异常文件数量。
     * @throws Exception 目录中存在不属于本存储的文件或超出扫描预算。
     */
    private func scanNames(): Array<String> {
        // names：在扫描预算内收集的平级文件名。
        let names = ArrayList<String>()
        Directory.walk(
            directory,
            {
                entry =>
                    if (entry.isSymbolicLink() || !entry.isRegular() || names.size >=
                        config.maxRetainedTasks * STORE_FILES_PER_RECORD + STORE_EXTRA_FILES) {
                        throw IllegalArgumentException("Invalid result store directory contents")
                    }
                    if (entry.name != RESULT_STORE_IDENTITY && entry.name != RESULT_STORE_LEASE &&
                        !entry.name.startsWith(RESULT_TEMP_PREFIX) && !managedName(entry.name, ".result") &&
                        !managedName(entry.name, ".ack")) {
                        throw IllegalArgumentException("Unknown file in result store directory")
                    }
                    names.add(entry.name)
                    true
            }
        )
        return names.toArray()
    }

    /**
     * 校验目录绑定的服务端身份和回调地址，身份文件以不可覆盖方式发布。
     * @param names 已通过目录内容检查的文件名。
     * @param candidateHostId 首次创建身份时采用的客户端实例标识。
     * @throws Exception 身份缺失、冲突、校验失败或身份文件无法创建。
     */
    private func validateIdentity(names: Array<String>, candidateHostId: String): Unit {
        // identity：目录允许使用的唯一通信和回调身份，不包含 Token。
        let identity = jsonObject(
            [("serverHost", JsonString(config.serverHost)), ("serverPort", JsonInt(Int64(config.serverPort))),
                ("namespaceId", JsonString(config.namespaceId)), ("groupName", JsonString(config.groupName)),
                ("bindHost", JsonString(config.bindHost)), ("advertiseHost", JsonString(config.advertiseHost)),
                ("port", JsonInt(Int64(config.port)))])
        // path：本目录的身份文件路径。
        let path = directory + "/" + RESULT_STORE_IDENTITY
        if (!exists(path)) {
            for (name in names) {
                if (!name.startsWith(RESULT_TEMP_PREFIX)) {
                    throw IllegalStateException("Result store identity is missing")
                }
            }
        }
        if (exists(path)) {
            // saved：包含稳定实例标识和目录所属身份的既有元数据。
            let saved = decodeStoredJson(readResultFile(path, MAX_STORE_IDENTITY_BYTES))
            if (!sameJson(objectValue(saved.get("identity") ?? throw IllegalArgumentException("Missing store identity")),
                identity)) {
                throw IllegalStateException("Result store endpoint or group identity mismatch")
            }
            clientId = textField(saved, "hostId")
        } else {
            clientId = if (candidateHostId.isEmpty()) {
                "cj-${DateTime.now().toUnixTimeStamp().toNanoseconds()}"
            } else {
                candidateHostId
            }
            // saved：实例标识与目录身份共同提交，不包含 Token。
            let saved = jsonObject([("identity", identity), ("hostId", JsonString(clientId))])
            publishJson(path, saved, encodeStoredJson(saved))
        }
        if (!clientId.startsWith("cj-") || clientId.size > MAX_STORED_HOST_ID_BYTES) {
            throw IllegalArgumentException("Invalid stored client instance identity")
        }
    }

    /**
     * 恢复单条终态并核对文件名、身份、确认标记及预算。
     * @param name 当前结果文件名。
     * @param restored 本轮完整恢复记录的输出集合。
     * @throws Exception 记录内容、身份、确认标记或空间预算不合法。
     */
    private func loadRecord(name: String, restored: ArrayList<StoredResult>): Unit {
        // bytes：有界读取且通过校验和验证的记录文件。
        let bytes = readResultFile(directory + "/" + name, MAX_STORE_RECORD_BYTES)
        // record：从文件恢复、尚待核对确认状态的终态记录。
        let record = StoredResult.decode(decodeStoredJson(bytes), false)
        // key：该原始调度对应的文件身份。
        let key = record.request.key
        if (name != resultName(key) || textField(record.request.raw, "namespaceId") != config.namespaceId ||
            textField(record.request.raw, "groupName") != config.groupName) {
            throw IllegalArgumentException("Stored result namespace, group or file name mismatch")
        }
        // acknowledged：独立确认文件通过内容检查后才认为已确认。
        let acknowledged = exists(ackPath(key))
        if (acknowledged) {
            requireAcknowledged(key)
        }
        if (acknowledged &&
            (DateTime.now().toUnixTimeStamp().toMilliseconds() - record.finishedAtMillis) / MILLISECONDS_PER_SECOND > config
            .resultRetentionSeconds) {
            removeIfExists(recordPath(key))
            removeIfExists(ackPath(key))
            return
        }
        if (sizes.size >= config.maxRetainedTasks || bytes.size + MAX_STORE_ACK_BYTES > config.maxResultStoreBytes - used) {
            throw IllegalStateException("Recovered results exceed configured capacity")
        }
        sizes[key] = bytes.size + MAX_STORE_ACK_BYTES
        used += bytes.size + MAX_STORE_ACK_BYTES
        restored.add(StoredResult(record.request, record.report, record.finishedAtMillis, acknowledged: acknowledged))
    }

    /**
     * 核对结果键对应的完整确认标记，缺失或损坏时禁止当作确认成功。
     * @param key 需要核对的结果去重键。
     * @throws IllegalStateException 确认标记缺失或与结果身份冲突。
     * @throws Exception 确认文件无法读取。
     */
    private func requireAcknowledged(key: String): Unit {
        // path：本结果对应的独立确认文件。
        let path = ackPath(key)
        if (!exists(path)) {
            throw IllegalStateException("Stored result acknowledgement is missing")
        }
        // saved：有界读取后的完整确认标记文本。
        let saved = String.fromUtf8(readResultFile(path, MAX_STORE_ACK_BYTES))
        if (saved != "${RESULT_ACK_MAGIC}${key}") {
            throw IllegalStateException("Invalid stored acknowledgement")
        }
    }

    /**
     * 在确认目录身份后清理中断写入的临时文件及已清理结果留下的确认标记。
     * @param names 打开本目录时已验证的文件列表。
     * @throws Exception 文件清理失败。
     */
    private func cleanupInterruptedFiles(names: Array<String>): Unit {
        for (name in names) {
            if (name.startsWith(RESULT_TEMP_PREFIX)) {
                removeIfExists(directory + "/" + name)
            } else if (name.endsWith(".ack") && !exists(directory + "/" + name[..name.size - 4] + ".result")) {
                removeIfExists(directory + "/" + name)
            }
        }
    }

    /**
     * 原子发布 JSON，不覆盖已有记录；同内容重试按成功处理。
     * @param path 本目录内的目标文件路径。
     * @param value 目标文件预期包含的 JSON 对象。
     * @param bytes 编码后的文件字节。
     * @throws Exception 已有文件冲突、内容损坏或新文件无法提交。
     */
    private func publishJson(path: String, value: JsonObject, bytes: Array<UInt8>): Unit {
        if (!exists(path)) {
            try {
                publishResultFile(directory, path, bytes)
                return
            } catch (error: Exception) {
                if (!exists(path)) {
                    throw error
                }
            }
        }
        // limit：身份文件采用更小的读取上限，避免异常元数据放大恢复内存。
        let limit = if (path.endsWith("/" + RESULT_STORE_IDENTITY)) {
            MAX_STORE_IDENTITY_BYTES
        } else {
            MAX_STORE_RECORD_BYTES
        }
        if (!sameJson(decodeStoredJson(readResultFile(path, limit)), value)) {
            throw IllegalStateException("Result store identity or immutable record conflict")
        }
    }

    /**
     * 仅允许由数值去重键组成的结果和确认文件名。
     * @param name 待检查的平级文件名。
     * @param suffix 预期的结果或确认后缀。
     */
    private func managedName(name: String, suffix: String): Bool {
        if (!name.startsWith("r_") || !name.endsWith(suffix)) {
            return false
        }
        for (byte in name[2..name.size - suffix.size].toArray()) {
            if (!((byte >= ASCII_DIGIT_START && byte <= ASCII_DIGIT_END) || byte == ASCII_UNDERSCORE || byte ==
                ASCII_HYPHEN)) {
                return false
            }
        }
        return true
    }

    /**
     * 从受信任的数值去重键生成结果文件名。
     * @param key 调度请求的去重键。
     */
    private func resultName(key: String): String {
        "r_${key.replace(":", "_")}.result"
    }

    /**
     * 定位本目录内的结果文件。
     * @param key 调度请求的去重键。
     */
    private func recordPath(key: String): String {
        directory + "/" + resultName(key)
    }

    /**
     * 定位本目录内的确认文件。
     * @param key 调度请求的去重键。
     */
    private func ackPath(key: String): String {
        directory + "/r_${key.replace(":", "_")}.ack"
    }

    /**
     * 文件操作前要求目录已经完成打开及恢复；调用方持有本对象锁。
     * @throws IllegalStateException 存储尚未打开或已经关闭。
     */
    private func requireOpen(): Unit {
        if (!opened.load()) {
            throw IllegalStateException("Result store is not open")
        }
    }

    /**
     * 释放一个在途空间预留；调用方持有本对象锁。
     * @param key 待释放预留的任务键。
     */
    private func releaseReserved(key: String): Unit {
        if (let Some(size) <- reservations.get(key)) {
            reserved -= size
            reservations.remove(key)
        }
    }

    /** 更新供健康接口读取的原子容量快照；调用方持有本对象锁。 */
    private func updateBudget(): Unit {
        remaining.store(config.maxResultStoreBytes - used - reserved)
        available.store(config.maxRetainedTasks - sizes.size - reservations.size)
    }

    /**
     * 记录一个尚未恢复的存储操作故障；调用方持有本对象锁。
     * @param operation 操作名称和任务键组成的恢复标识。
     */
    private func markFailure(operation: String): Unit {
        failures.add(operation)
        faults.store(failures.size)
    }

    /**
     * 只清除已经恢复的同一操作故障；调用方持有本对象锁。
     * @param operation 已经成功的操作恢复标识。
     */
    private func clearFailure(operation: String): Unit {
        failures.remove(operation)
        faults.store(failures.size)
    }
}
