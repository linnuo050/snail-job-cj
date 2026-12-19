package snailjob_test_runner

import std.collection.ArrayList
import std.env.{getProcessId, getStdOut, getVariable, getWorkingDirectory}
import std.fs.{Directory, File, Path, canonicalize, copy, exists}
import std.process.execute
import std.time.DateTime

/**
 * 从当前目录向上定位 SDK，测试入口既可由 cjpm 运行，也可直接运行构建产物。
 */
func findProjectRoot(): Path {
    // current：由标准库规范化的当前工作目录，不依赖盘符或平台分隔符。
    var current = canonicalize(getWorkingDirectory())
    while (true) {
        if (exists(current.toString() + "/src/snail_job_client.cj") && exists(current.toString() + "/tests/main.cj") &&
            exists(current.toString() + "/vendor/h2c/cjpm.toml")) {
            return current
        }
        // parent：当前候选目录的父目录，根目录不再向上搜索。
        let parent = current.parent
        if (parent.isEmpty() || parent == current) {
            break
        }
        current = parent
    }
    throw IllegalStateException("Run the test entry from within the SDK directory")
}

/**
 * 将路径编码为 TOML 基本字符串，保留空格、引号和平台路径分隔符。
 * @param value 需要写入临时清单的绝对路径。
 */
func tomlString(value: String): String {
    return "\"" + value
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t") + "\""
}

/**
 * 将平级仓颉源文件复制到同包验收工程，前缀避免 SDK 和测试文件同名。
 * @param source 原始源码目录。
 * @param destination 本次新建的测试源码目录。
 * @param prefix 用于区分 SDK 与测试源文件的文件名前缀。
 */
func copySources(source: Path, destination: Path, prefix: String): Unit {
    // entry：当前目录项的元数据，只复制普通仓颉源文件，不递归复制构建产物。
    Directory.walk(
        source,
        {
            entry =>
                if (entry.isRegular() && !entry.isSymbolicLink() && entry.name.endsWith(".cj")) {
                    copy(entry.path, to: Path(destination.toString() + "/" + prefix + entry.name))
                }
                true
        }
    )
}

/**
 * 沿用 SDK 的依赖及目标平台声明，只将临时测试工程改成可执行产物。
 * @param root 已确认的 SDK 根目录。
 * @param suite 本次新建的独立测试工程目录。
 */
func writeTestManifest(root: Path, suite: Path): Unit {
    // original：正式 SDK 清单，作为唯一的依赖配置来源。
    let original = String.fromUtf8(File.readFrom(root.toString() + "/cjpm.toml"))
    if (!original.contains("output-type = \"static\"") || !original.contains("path = \"vendor/h2c\"")) {
        throw IllegalStateException("SDK manifest layout changed; update test staging rules")
    }
    // dependency：临时工程指回正式传输依赖的绝对路径，仅写入忽略的 target 目录。
    let dependency = tomlString(root.toString() + "/vendor/h2c")
    // manifest：保留各目标 stdx 声明的测试清单，由 cjpm 选择当前目标及链接产物。
    let manifest = original
        .replace("output-type = \"static\"", "output-type = \"executable\"")
        .replace("path = \"vendor/h2c\"", "path = " + dependency)
    File.writeTo(suite.toString() + "/cjpm.toml", manifest.toArray())
}

/**
 * 在构建输出目录中定位唯一默认可执行产物，不依赖操作系统后缀。
 * @param suite 已完成编译的临时测试工程。
 * @throws IllegalStateException 默认可执行产物缺失或存在多个候选。
 */
func nativeTestExecutable(suite: Path): String {
    // candidates：排除模块元数据后的默认产物路径。
    let candidates = ArrayList<String>()
    Directory.walk(
        suite.toString() + "/target/release/bin",
        {
            entry =>
                if (entry.isRegular() && !entry.isSymbolicLink() && !entry.name.endsWith(".cjo") && (entry.name == "main" ||
                    entry.name.startsWith("main."))) {
                    candidates.add(entry.path.toString())
                }
                true
        }
    )
    if (candidates.size != 1) {
        throw IllegalStateException("Expected one native SDK test executable")
    }
    return candidates[0]
}

/** 创建隔离的同包测试工程，通过标准 cjpm 构建运行，原样返回测试退出码。 */
main(): Int64 {
    try {
        // root：实际 SDK 根目录，第三方业务源码及正式配置不参与临时测试生成。
        let root = findProjectRoot()
        if ((getVariable("CANGJIE_STDX_PATH") ?? "").isEmpty()) {
            throw IllegalArgumentException("Set CANGJIE_STDX_PATH to the matching stdx binary directory")
        }
        // stamp：进程和时间组合的唯一标识，避免并行运行互相覆盖或复用陈旧源码。
        let stamp = "${getProcessId()}-${DateTime.now().toUnixTimeStamp().toNanoseconds()}"
        // suite：只创建新的 target 子目录，不递归删除或改写已有目录。
        let suite = Path(root.toString() + "/target/test-suite-" + stamp)
        // sources：本次 SDK 与测试同包编译的独立源码目录。
        let sources = Path(suite.toString() + "/src")
        Directory.create(sources, recursive: true)
        copySources(Path(root.toString() + "/src"), sources, "sdk_")
        copySources(Path(root.toString() + "/tests"), sources, "test_")
        writeTestManifest(root, suite)
        println("Running native SDK checks with cjpm: ${suite}")
        getStdOut().flush()
        // buildCode：只由 CJPM 编译，测试程序单独执行以取得真实退出码。
        let buildCode = execute("cjpm", ["build"], workingDirectory: Some(suite))
        if (buildCode != 0) {
            return buildCode
        }
        return execute(nativeTestExecutable(suite), [], workingDirectory: Some(suite))
    } catch (error: Exception) {
        // error：构建环境、目录复制或工具执行异常，不包含客户端业务认证配置。
        eprintln("Native test entry failed: ${error.message}")
        return 1
    }
}
