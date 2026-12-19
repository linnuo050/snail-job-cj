package snailjob

import std.collection.ArrayList
import std.fs.{File, FileInfo, HardLink, OpenMode, removeIfExists}
import stdx.encoding.json.{JsonObject, JsonValue}

/**
 * 对原始数据计算 Adler-32，检测非恶意截断和内容损坏，不承担认证职责。
 * @param bytes 待校验的数据字节。
 * @return 校验值的十进制表示。
 */
func resultChecksum(bytes: Array<UInt8>): String {
    // low：低位累加器。
    var low: UInt64 = 1
    // high：高位累加器。
    var high: UInt64 = 0
    // byte：参与本轮校验的原始字节。
    for (byte in bytes) {
        low = (low + UInt64(byte)) % ADLER_MODULUS
        high = (high + low) % ADLER_MODULUS
    }
    return ((high << ADLER_HIGH_BITS) | low).toString()
}

/**
 * 将 JSON 记录编码为带版本和校验头的文件内容。
 * @param value 需要持久化的记录或目录身份。
 * @throws IllegalArgumentException 编码后的记录超过大小上限。
 */
func encodeStoredJson(value: JsonObject): Array<UInt8> {
    // body：校验及写入共同使用的 JSON 字节。
    let body = value.toJsonString().toArray()
    // header：标记格式版本及正文校验值的文件头。
    let header = "${RESULT_STORE_MAGIC}:${resultChecksum(body)}\n".toArray()
    if (header.size + body.size > MAX_STORE_RECORD_BYTES) {
        throw IllegalArgumentException("Result store record exceeds size limit")
    }
    // output：按头和正文顺序拼接的文件内容。
    let output = ArrayList<UInt8>()
    output.add(all: header)
    output.add(all: body)
    return output.toArray()
}

/**
 * 校验文件头、校验和及 JSON 对象类型，损坏记录不参与恢复。
 * @param bytes 已有界读取的文件字节。
 * @throws IllegalArgumentException 文件格式、校验和或 JSON 类型非法。
 */
func decodeStoredJson(bytes: Array<UInt8>): JsonObject {
    // separator：首个换行字节的位置，负数表示尚未找到。
    var separator: Int64 = -1
    // index：只在受限文件头内扫描的字节位置。
    for (index in 0..min(bytes.size, MAX_STORE_HEADER_BYTES)) {
        if (bytes[index] == STORE_LINE_FEED) {
            separator = index
            break
        }
    }
    if (separator < 0) {
        throw IllegalArgumentException("Invalid result store header")
    }
    // header：包含格式版本及校验值的文本头。
    let header = String.fromUtf8(bytes[..separator]).split(":")
    // body：文件头之后的 JSON 正文。
    let body = bytes[separator + 1..]
    // checksum：对完整正文计算的期望校验值。
    let checksum = resultChecksum(body)
    if (header.size != 2 || header[0] != RESULT_STORE_MAGIC || header[1] != checksum) {
        throw IllegalArgumentException("Result store version or checksum mismatch")
    }
    return objectValue(JsonValue.fromStr(String.fromUtf8(body)))
}

/**
 * 以固定块读取普通文件，既检查元数据也限制实际读取量。
 * @param path 已限定在结果目录内的文件路径。
 * @param limit 本次允许读取的最大字节数。
 * @throws IllegalArgumentException 文件不是普通文件或超过读取上限。
 * @throws Exception 文件无法打开、读取或关闭。
 */
func readResultFile(path: String, limit: Int64): Array<UInt8> {
    // info：读取前检查的文件元数据，拒绝软链接。
    let info = FileInfo(path)
    if (info.isSymbolicLink() || !info.isRegular() || info.size > limit) {
        throw IllegalArgumentException("Invalid result store file")
    }
    // file：本次读取独占的文件流。
    let file = File(path, OpenMode.Read)
    try {
        // output：已读取且未超过预算的字节集合。
        let output = ArrayList<UInt8>()
        // chunk：固定大小的读取缓冲区。
        let chunk = Array<UInt8>(RPC_READ_CHUNK_BYTES, repeat: 0)
        // count：本次读取的有效字节数。
        var count = file.read(chunk)
        while (count > 0) {
            if (output.size + count > limit) {
                throw IllegalArgumentException("Result store file grew beyond size limit")
            }
            output.add(all: chunk[..count])
            count = file.read(chunk)
        }
        return output.toArray()
    } finally {
        file.close()
    }
}

/**
 * 写入同目录独占临时文件，关闭后以不可覆盖硬链接原子发布。
 * @param directory 已校验的专用目录。
 * @param path 目标文件的固定完整路径。
 * @param bytes 需要发布的完整字节。
 * @throws Exception 临时文件、正文写入或硬链接提交失败。
 */
func publishResultFile(directory: String, path: String, bytes: Array<UInt8>): Unit {
    // file：由标准库独占创建，失败时不会误清理其他写入者的文件。
    let file = File.createTemp(directory)
    // temporary：刚创建文件的真实路径，用于提交后清理临时链接。
    let temporary = file.info.path.toString()
    try {
        try {
            file.write(bytes)
        } finally {
            file.close()
        }
        HardLink.create(path, to: temporary)
    } finally {
        try {
            removeIfExists(temporary)
        } catch (_: Exception) {
            // 不影响已经提交的目标文件，下一次打开存储时再次清理。
            ()
        }
    }
}
