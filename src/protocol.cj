package snailjob

import std.collection.{ArrayList, HashMap}
import std.io.InputStream

// MAX_RPC_BYTES：单条 protobuf 消息上限 4 MiB，不包含 5 字节 gRPC 帧头。
const MAX_RPC_BYTES: Int64 = 4 * 1024 * 1024
// GRPC_METHOD：SnailJob unary gRPC 的固定 HTTP 路径。
let GRPC_METHOD = "/UnaryRequest/unaryRequest"

/**
 * SnailJob unary RPC 请求，包含关联标识、业务路径、元数据和参数体。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RpcRequest {
    // reqId：请求与响应之间的 64 位关联标识。
    var reqId: Int64 = 0
    // uri：SnailJob RPC 业务路径。
    var uri = ""
    // headers：认证、路由及版本等 RPC 元数据。
    var headers = HashMap<String, String>()
    // body：JSON 数组形式的 RPC 参数文本。
    var body = ""
}

/**
 * SnailJob unary RPC 响应，包含关联标识、应用状态及响应数据。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class RpcResponse {
    // reqId：请求与响应之间的 64 位关联标识。
    var reqId: Int64 = 0
    // status：SnailJob 应用响应状态，1 表示接受，其他值表示拒绝。
    var status: Int64 = RPC_STATUS_REJECTED
    // message：服务端应用响应说明或拒绝原因。
    var message = ""
    // data：RPC 返回的数据文本，例如 true 确认值。
    var data = ""
}

/**
 * 协议所需的最小 protobuf 编码器，无需 JVM 序列化组件。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ProtoWriter {
    // buffer：逐字节追加的 protobuf 编码输出缓冲区。
    let buffer = ArrayList<UInt8>()

    /**
     * 按每次 7 位低位片段编码无符号整数，以最高位表示后续字节。
     * @param value 需要编码的无符号整数。
     */
    func varint(value: UInt64): Unit {
        // remaining：尚未编码的变长整数高位部分。
        var remaining = value
        while (remaining >= UInt64(PROTOBUF_VARINT_CONTINUATION)) {
            buffer.add(UInt8(remaining & UInt64(PROTOBUF_VARINT_PAYLOAD_MASK)) | PROTOBUF_VARINT_CONTINUATION)
            remaining = remaining >> PROTOBUF_VARINT_GROUP_BITS
        }
        buffer.add(UInt8(remaining))
    }

    /**
     * 按 wire type 为 0 编码 protobuf 整数字段。
     * @param field protobuf 字段编号。
     * @param value 当前字段值或变长整数累积值。
     */
    func number(field: UInt64, value: Int64): Unit {
        varint(field << PROTOBUF_WIRE_BITS)
        varint(UInt64(value))
    }

    /**
     * 先编码字段标记和字节长度，再追加原始字节。
     * @param field protobuf 字段编号。
     * @param value 需要原样写入的字段字节。
     */
    func bytes(field: UInt64, value: Array<UInt8>): Unit {
        varint((field << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES)
        varint(UInt64(value.size))
        buffer.add(all: value)
    }

    /**
     * 将字符串转换为 UTF-8 字节，按长度前缀字段写入。
     * @param field protobuf 字段编号。
     * @param value 需要按 UTF-8 编码的字段文本。
     */
    func text(field: UInt64, value: String): Unit {
        bytes(field, value.toArray())
    }
    /**
     * 复制已写入的字节并返回完整 protobuf 消息体。
     */
    func finish(): Array<UInt8> {
        return buffer.toArray()
    }
}

/**
 * 带长度和边界校验的 protobuf 读取器，跳过未知字段以兼容协议扩展。
 *
 * @author hzf01
 * @date 2026-12-18
 */
class ProtoReader {
    // buffer：只读 protobuf 消息字节，游标在 offset 中单独维护。
    let buffer: Array<UInt8>
    // offset：输入缓冲区中下一个待读取字节的索引。
    var offset: Int64 = 0

    /**
     * 校验消息不超过 4 MiB，并以首字节为读取起点保存输入。
     * @param buffer 只读 protobuf 消息字节，游标在 offset 中单独维护。
     * @throws IllegalArgumentException 输入消息超过协议大小上限。
     */
    init(buffer: Array<UInt8>) {
        if (buffer.size > MAX_RPC_BYTES) {
            throw IllegalArgumentException("Protobuf message too large")
        }
        this.buffer = buffer
    }

    /**
     * 检查输入缓冲区是否还有未读取字节。
     */
    func remaining(): Bool {
        return offset < buffer.size
    }
    /**
     * 解码无符号 64 位变长整数，检查消息截断和超过 64 位的溢出。
     * @throws IllegalArgumentException 变长整数被截断、溢出或编码非法。
     */
    func varint(): UInt64 {
        // value：当前已累积解码的无符号 64 位整数。
        var value: UInt64 = 0
        // shift：变长整数当前片段需要左移的位数。
        var shift: UInt64 = 0
        while (shift < PROTOBUF_VARINT_SHIFT_LIMIT) {
            if (!remaining()) {
                throw IllegalArgumentException("Truncated protobuf varint")
            }
            // next：本次读取的一个变长整数编码字节。
            let next = buffer[offset]
            offset++
            if (shift == PROTOBUF_VARINT_LAST_SHIFT && next > PROTOBUF_VARINT_MAX_LAST_BYTE) {
                throw IllegalArgumentException("Protobuf varint overflow")
            }
            value = value | (UInt64(next & PROTOBUF_VARINT_PAYLOAD_MASK) << shift)
            if ((next & PROTOBUF_VARINT_CONTINUATION) == 0) {
                return value
            }
            shift += PROTOBUF_VARINT_GROUP_BITS
        }
        throw IllegalArgumentException("Invalid protobuf varint")
    }

    /**
     * 解码字段长度，检查剩余缓冲区后读取并推进游标。
     * @throws IllegalArgumentException 长度前缀非法或字段内容被截断。
     */
    func bytes(): Array<UInt8> {
        // count：从长度前缀解析的字段字节数，读取前校验边界。
        let count = varint()
        if (count > UInt64(buffer.size - offset)) {
            throw IllegalArgumentException("Truncated protobuf field")
        }
        // result：从输入缓冲区取出的当前字段字节副本。
        let result = buffer[offset..offset + Int64(count)]
        offset += Int64(count)
        return result
    }

    /**
     * 读取长度前缀字节并按 UTF-8 解码，非法字节由字符串解码器拒绝。
     */
    func text(): String {
        return String.fromUtf8(bytes())
    }
    /**
     * 按 wire type 跳过未知字段，不支持的类型直接拒绝。
     * @param wire protobuf 字段的 wire type。
     * @throws IllegalArgumentException wire type 不受支持或输入内容被截断。
     */
    func skip(wire: UInt64): Unit {
        // 使用条件匹配引用常量，避免常量名被解释为新的绑定变量。
        match {
            case wire == PROTOBUF_WIRE_VARINT =>
                varint()
                ()
            case wire == PROTOBUF_WIRE_FIXED64 => advance(PROTOBUF_FIXED64_BYTES)
            case wire == PROTOBUF_WIRE_BYTES =>
                bytes()
                ()
            case wire == PROTOBUF_WIRE_FIXED32 => advance(PROTOBUF_FIXED32_BYTES)
            case _ => throw IllegalArgumentException("Unsupported protobuf wire type")
        }
    }

    /**
     * 带边界校验地移动游标，避免固定长度字段越界。
     * @param count 需要跳过的固定长度字段字节数。
     * @throws IllegalArgumentException 跳过的定长字段超出输入边界。
     */
    private func advance(count: Int64): Unit {
        if (count > buffer.size - offset) {
            throw IllegalArgumentException("Truncated protobuf fixed field")
        }
        offset += count
    }
}

/**
 * 按协议字段编号编码请求标识、嵌套元数据和参数体。
 * @param request 待编码或正在填充字段的 RPC 请求。
 */
func encodeRequest(request: RpcRequest): Array<UInt8> {
    // metadata：protobuf 元数据消息的编码器。
    let metadata = ProtoWriter()
    metadata.text(PROTOBUF_METADATA_URI_FIELD, request.uri)
    // key：元数据映射条目的键。
    // value：当前字段值或变长整数累积值。
    for ((key, value) in request.headers) {
        // entry：单个字符串元数据条目的 protobuf 编解码器。
        let entry = ProtoWriter()
        entry.text(PROTOBUF_MAP_KEY_FIELD, key)
        entry.text(PROTOBUF_MAP_VALUE_FIELD, value)
        metadata.bytes(PROTOBUF_METADATA_HEADERS_FIELD, entry.finish())
    }
    // message：承载请求标识、元数据和参数体的外层 protobuf 编码器。
    let message = ProtoWriter()
    message.number(PROTOBUF_REQUEST_ID_FIELD, request.reqId)
    message.bytes(PROTOBUF_REQUEST_METADATA_FIELD, metadata.finish())
    message.text(PROTOBUF_REQUEST_BODY_FIELD, request.body)
    return message.finish()
}

/**
 * 解码请求并跳过未知字段，缺少业务路径时拒绝请求。
 * @param bytes 待解析的 protobuf 原始字节。
 * @throws IllegalArgumentException 请求字段编码非法或缺少业务路径。
 */
func decodeRequest(bytes: Array<UInt8>): RpcRequest {
    // request：待编码或正在填充字段的 RPC 请求。
    let request = RpcRequest()
    // reader：带长度和边界校验的 protobuf 读取器。
    let reader = ProtoReader(bytes)
    while (reader.remaining()) {
        // tag：protobuf 字段编号与 wire type 组合的标记。
        let tag = reader.varint()
        match {
            case tag == PROTOBUF_REQUEST_ID_TAG => request.reqId = Int64(reader.varint())
            case tag == PROTOBUF_REQUEST_METADATA_TAG => decodeMetadata(reader.bytes(), request)
            case tag == PROTOBUF_REQUEST_BODY_TAG => request.body = reader.text()
            case _ => reader.skip(tag & PROTOBUF_WIRE_MASK)
        }
    }
    if (request.uri.isEmpty()) {
        throw IllegalArgumentException("Missing RPC URI")
    }
    return request
}

/**
 * 解析业务路径及字符串元数据映射，跳过未知字段。
 * @param bytes 待解析的 protobuf 原始字节。
 * @param request 待编码或正在填充字段的 RPC 请求。
 */
func decodeMetadata(bytes: Array<UInt8>, request: RpcRequest): Unit {
    // reader：带长度和边界校验的 protobuf 读取器。
    let reader = ProtoReader(bytes)
    while (reader.remaining()) {
        // tag：protobuf 字段编号与 wire type 组合的标记。
        let tag = reader.varint()
        match {
            case tag == PROTOBUF_METADATA_URI_TAG => request.uri = reader.text()
            case tag == PROTOBUF_METADATA_HEADERS_TAG =>
                // entry：单个字符串元数据条目的 protobuf 编解码器。
                let entry = ProtoReader(reader.bytes())
                // key：元数据映射条目的键。
                var key = ""
                // value：当前字段值或变长整数累积值。
                var value = ""
                while (entry.remaining()) {
                    // item：元数据映射条目的内部字段标记。
                    let item = entry.varint()
                    match {
                        case item == PROTOBUF_MAP_KEY_TAG => key = entry.text()
                        case item == PROTOBUF_MAP_VALUE_TAG => value = entry.text()
                        case _ => entry.skip(item & PROTOBUF_WIRE_MASK)
                    }
                }
                request.headers[key] = value
            case _ => reader.skip(tag & PROTOBUF_WIRE_MASK)
        }
    }
}

/**
 * 按协议字段编号编码 RPC 响应。
 * @param response 待编码或正在填充字段的 RPC 响应。
 */
func encodeResponse(response: RpcResponse): Array<UInt8> {
    // message：承载响应关联标识、应用状态、说明和数据的 protobuf 编码器。
    let message = ProtoWriter()
    message.number(PROTOBUF_RESPONSE_ID_FIELD, response.reqId)
    message.number(PROTOBUF_RESPONSE_STATUS_FIELD, response.status)
    message.text(PROTOBUF_RESPONSE_MESSAGE_FIELD, response.message)
    message.text(PROTOBUF_RESPONSE_DATA_FIELD, response.data)
    return message.finish()
}

/**
 * 解码响应并跳过未知 protobuf 字段。
 * @param bytes 待解析的 protobuf 原始字节。
 */
func decodeResponse(bytes: Array<UInt8>): RpcResponse {
    // response：待编码或正在填充字段的 RPC 响应。
    let response = RpcResponse()
    // reader：带长度和边界校验的 protobuf 读取器。
    let reader = ProtoReader(bytes)
    while (reader.remaining()) {
        // tag：protobuf 字段编号与 wire type 组合的标记。
        let tag = reader.varint()
        match {
            case tag == PROTOBUF_RESPONSE_ID_TAG => response.reqId = Int64(reader.varint())
            case tag == PROTOBUF_RESPONSE_STATUS_TAG => response.status = Int64(reader.varint())
            case tag == PROTOBUF_RESPONSE_MESSAGE_TAG => response.message = reader.text()
            case tag == PROTOBUF_RESPONSE_DATA_TAG => response.data = reader.text()
            case _ => reader.skip(tag & PROTOBUF_WIRE_MASK)
        }
    }
    return response
}

/**
 * 为未压缩 protobuf 消息添加 5 字节 gRPC 帧头，并限制长度。
 * @param message 待封装为单条未压缩 gRPC 帧的 protobuf 消息体。
 * @throws IllegalArgumentException 待封装消息超过大小上限。
 */
func grpcFrame(message: Array<UInt8>): Array<UInt8> {
    if (message.size > MAX_RPC_BYTES) {
        throw IllegalArgumentException("RPC message too large")
    }
    // size：消息体长度，编码到网络字节序帧头。
    let size = UInt32(message.size)
    // frame：包含压缩标志、网络字节序长度及消息体的 gRPC 帧。
    // gRPC 的 32 位长度采用网络字节序，分别取偏移 24、16、8、0 位的字节。
    let frame = ArrayList<UInt8>(
        [GRPC_UNCOMPRESSED_FLAG, UInt8(size >> 24), UInt8((size >> 16) & GRPC_LENGTH_BYTE_MASK),
            UInt8((size >> 8) & GRPC_LENGTH_BYTE_MASK), UInt8(size & GRPC_LENGTH_BYTE_MASK)])
    frame.add(all: message)
    return frame.toArray()
}

/**
 * 有界读取单条 unary gRPC 帧，拒绝压缩、长度错误和额外帧。
 * @param stream 需要有界读取的 RPC 输入流。
 * @return 去除 5 字节 gRPC 帧头后的单条 protobuf 消息体。
 * @throws IllegalArgumentException 消息超限、被压缩、缺少帧头或帧长度不匹配。
 * @throws Exception 底层输入流读取失败。
 */
func readRpcBody(stream: InputStream): Array<UInt8> {
    // bytes：分块读取后累积的 gRPC 帧字节，包含 5 字节帧头。
    let bytes = ArrayList<UInt8>()
    // chunk：分块读取 RPC 响应使用的 8 KiB 缓冲区。
    let chunk = Array<UInt8>(RPC_READ_CHUNK_BYTES, repeat: 0)
    // count：本轮输入流读取到的有效字节数。
    var count = stream.read(chunk)
    while (count > 0) {
        if (bytes.size + count > MAX_RPC_BYTES + GRPC_FRAME_HEADER_BYTES) {
            throw IllegalArgumentException("RPC body too large")
        }
        bytes.add(all: chunk[..count])
        count = stream.read(chunk)
    }
    // body：已经有界读取完毕、等待检查帧头和长度的 gRPC 数据。
    let body = bytes.toArray()
    if (body.size < GRPC_FRAME_HEADER_BYTES || body[0] != GRPC_UNCOMPRESSED_FLAG) {
        throw IllegalArgumentException("Missing or compressed gRPC frame")
    }
    // size：消息体长度，编码到网络字节序帧头。
    // body[0] 是压缩标志，后续四个字节按网络字节序组成长度。
    let size = (UInt32(body[1]) << 24) | (UInt32(body[2]) << 16) | (UInt32(body[3]) << 8) | UInt32(body[4])
    if (Int64(size) != body.size - GRPC_FRAME_HEADER_BYTES) {
        throw IllegalArgumentException("Invalid unary gRPC frame length")
    }
    return body[GRPC_FRAME_HEADER_BYTES..]
}
