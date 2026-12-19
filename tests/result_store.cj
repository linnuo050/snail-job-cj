package snailjob

import std.env.getTempDirectory
import std.fs.{Directory, File, FileInfo, Path, canonicalize, exists, removeIfExists}
import std.time.DateTime
import stdx.encoding.json.{JsonInt, JsonString}

/** 创建测试独占临时目录，真实服务端身份不参与本地存储测试。 */
func resultTestDirectory(): Path {
    Directory.createTemp(getTempDirectory())
}

/**
 * 只清理本测试创建、位于系统临时目录内且不是软链接的目录。
 * @param directory 测试创建的目录。
 * @throws IllegalArgumentException 清理目标不满足临时目录约束。
 */
func removeResultTestDirectory(directory: Path): Unit {
    if (!exists(directory)) {
        return
    }
    // resolved：经过规范化的实际测试目录。
    let resolved = canonicalize(directory)
    if (FileInfo(directory).isSymbolicLink() ||
        !resolved.toString().startsWith(canonicalize(getTempDirectory()).toString() + Path.Separator)) {
        throw IllegalArgumentException("Unexpected result test cleanup target")
    }
    removeIfExists(resolved, recursive: true)
}

/**
 * 构造合法终态样本，协议期望值使用独立字面量。
 * @param config 样本所属的模拟客户端身份。
 * @param taskId 用于区分不同样本的任务标识。
 */
func storedFixture(config: ClientConfig, taskId: Int64): StoredResult {
    // request：样本原始调度，保留 64 位任务身份。
    let request = DispatchRequest(
        jsonObject(
            [("namespaceId", JsonString(config.namespaceId)), ("groupName", JsonString(config.groupName)),
                ("jobId", JsonInt(900)), ("taskBatchId", JsonInt(taskId + 10000)), ("taskId", JsonInt(taskId)),
                ("taskType", JsonInt(1)), ("executorType", JsonInt(3)), ("executorInfo", JsonString("work")),
                ("executorTimeout", JsonInt(60)), ("retryCount", JsonInt(0)), ("retryScene", JsonInt(0)),
                ("argsStr", JsonString("{}"))]))
    // report：与原始身份一致的成功结果。
    let report = jsonObject(
        [("jobId", JsonInt(900)), ("taskBatchId", JsonInt(taskId + 10000)), ("taskId", JsonInt(taskId)),
            ("taskType", JsonInt(1)), ("groupName", JsonString(config.groupName)), ("taskStatus", JsonInt(3)),
            ("retryScene", JsonInt(0)), ("executeResult", ExecuteResult
                .success(result: JsonString("中文结果"))
                .toJson())])
    return StoredResult(request, report, DateTime.now().toUnixTimeStamp().toMilliseconds())
}

/** 依次验证记录格式、目录归属、确认、容量和损坏恢复边界。 */
func resultStoreChecks(): Unit {
    check(resultChecksum("Wikipedia".toArray()) == "300286872", "Adler-32 independent golden value")
    // config：只用于本地文件测试，不发起网络连接。
    let config = runtimeConfig(1)
    // directory：本轮测试独占的本地目录。
    let directory = resultTestDirectory()
    config.resultStoreDirectory = directory.toString()
    config.maxResultStoreBytes = 8 * 1024 * 1024
    try {
        storeRoundTripChecks(config)
        storeBudgetChecks(config)
        storeCorruptionChecks(config)
    } finally {
        removeResultTestDirectory(directory)
    }
}

/**
 * 验证单写入者保护、终态恢复、确认标记和 Token 不落盘。
 * @param config 测试独占目录及模拟身份。
 */
func storeRoundTripChecks(config: ClientConfig): Unit {
    // first：首次打开并创建终态记录的存储。
    let first = ResultStore(config)
    try {
        check(first.open().isEmpty(), "new result directory starts empty")
        // contender：同一目录的并发写入者，不能抢占存活进程。
        let contender = ResultStore(config)
        try {
            check(
                rejects(
                    {
                        =>
                            contender.open()
                            ()
                    }
                ),
                "live writer cannot be replaced"
            )
        } finally {
            contender.close()
        }
        // record：完整终态样本。
        let record = storedFixture(config, 1)
        first.reserve(record.request)
        first.save(record)
        check(first.healthy(), "result commit leaves healthy storage")
        check(!String.fromUtf8(File.readFrom(config.resultStoreDirectory + "/identity.sjr")).contains(config.token),
            "directory identity excludes token")
    } finally {
        first.close()
    }
    // second：模拟新客户端在同一身份下恢复目录。
    let second = ResultStore(config)
    try {
        // restored：只恢复终态和补报信息，不调用业务执行器。
        let restored = second.open()
        check(restored.size == 1 && !restored[0].acknowledged && restored[0].request.taskId == 1,
            "unconfirmed terminal result survives store reopen")
        second.acknowledge(restored[0].request.key)
    } finally {
        second.close()
    }
    // rotated：更换凭据不会改变结果目录所属的分组和回调身份。
    let rotated = config.snapshot()
    rotated.token = "rotated-native-test-token"
    // third：恢复已经明确确认的终态记录。
    let third = ResultStore(rotated)
    try {
        check(third.open()[0].acknowledged, "acknowledgement survives reopen and token rotation")
    } finally {
        third.close()
    }
    // other：不允许其他分组接管本目录。
    let other = config.snapshot()
    other.groupName = "another-native-group"
    // rejected：身份不匹配的存储实例。
    let rejected = ResultStore(other)
    try {
        check(
            rejects(
                {
                    =>
                        rejected.open()
                        ()
                }
            ),
            "store identity prevents cross-group recovery"
        )
    } finally {
        rejected.close()
    }
}

/**
 * 验证终态前的空间预留和接收失败释放，不提前清理旧记录。
 * @param config 设为八 MiB 预算的测试配置。
 */
func storeBudgetChecks(config: ClientConfig): Unit {
    // store：包含上一用例保留记录的存储。
    let store = ResultStore(config)
    try {
        store.open()
        store.reserve(storedFixture(config, 10).request)
        store.reserve(storedFixture(config, 11).request)
        store.reserve(storedFixture(config, 12).request)
        check(rejects({=> store.reserve(storedFixture(config, 13).request)}),
            "worst-case result reservations bound disk capacity")
        store.releaseReservation(storedFixture(config, 11).request.key)
        check(!rejects({=> store.reserve(storedFixture(config, 13).request)}),
            "failed admission can release result reservation")
        check(store.healthy(), "capacity rejection is distinct from storage IO failure")
    } finally {
        store.close()
    }
}

/**
 * 验证校验和损坏拒绝恢复，以及未提交临时文件可被安全清理。
 * @param config 测试目录及身份。
 */
func storeCorruptionChecks(config: ClientConfig): Unit {
    // path：前述用例已经提交的不可变记录。
    let path = config.resultStoreDirectory + "/r_10001_1_0_0.result"
    // original：故障注入前的完整文件字节。
    let original = File.readFrom(path)
    File.appendTo(path, [UInt8(0)])
    // corrupt：不能静默跳过损坏记录的恢复实例。
    let corrupt = ResultStore(config)
    try {
        check(
            rejects(
                {
                    =>
                        corrupt.open()
                        ()
                }
            ),
            "corrupt committed record fails startup closed"
        )
    } finally {
        corrupt.close()
    }
    File.writeTo(path, original)
    File.writeTo(config.resultStoreDirectory + "/tmpFileInterrupted", [UInt8(1)])
    // recovered：完整记录仍可恢复，未提交临时文件不被误认为终态。
    let recovered = ResultStore(config)
    try {
        check(recovered.open().size == 1, "recovery ignores incomplete temporary writes")
        check(!exists(config.resultStoreDirectory + "/tmpFileInterrupted"),
            "interrupted temporary file cleaned after identity check")
    } finally {
        recovered.close()
    }
}
