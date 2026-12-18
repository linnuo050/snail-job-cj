/**
 * protobuf 消息字段和 gRPC wire 编码常量。
 *
 * @author hzf01
 * @date 2026-12-18
 */
package snailjob

// protobuf wire 编码及 SnailJob 消息字段，均为包内编译期常量。
// 字段标记低 3 位用于表示 wire type。
const PROTOBUF_WIRE_BITS: UInt64 = 3
// 从字段标记提取 wire type 的低位掩码。
const PROTOBUF_WIRE_MASK: UInt64 = 0x07
// 变长整数 wire type。
const PROTOBUF_WIRE_VARINT: UInt64 = 0
// 64 位定长字段 wire type。
const PROTOBUF_WIRE_FIXED64: UInt64 = 1
// 长度前缀字段 wire type。
const PROTOBUF_WIRE_BYTES: UInt64 = 2
// 32 位定长字段 wire type。
const PROTOBUF_WIRE_FIXED32: UInt64 = 5
// 64 位定长字段需要跳过的字节数。
const PROTOBUF_FIXED64_BYTES: Int64 = 8
// 32 位定长字段需要跳过的字节数。
const PROTOBUF_FIXED32_BYTES: Int64 = 4
// 变长整数每个字节的低 7 位有效载荷掩码。
const PROTOBUF_VARINT_PAYLOAD_MASK: UInt8 = 0x7F
// 变长整数表示后续仍有字节的最高位标记。
const PROTOBUF_VARINT_CONTINUATION: UInt8 = 0x80
// 每个变长整数字节携带的有效位数。
const PROTOBUF_VARINT_GROUP_BITS: UInt64 = 7
// 64 位整数最后一个有效片段的位偏移。
const PROTOBUF_VARINT_LAST_SHIFT: UInt64 = 63
// 最多读取 10 个七位片段的循环边界。
const PROTOBUF_VARINT_SHIFT_LIMIT: UInt64 = 70
// 第十个字节最多只能携带一个有效位。
const PROTOBUF_VARINT_MAX_LAST_BYTE: UInt8 = 1
// 将 32 位网络字节序长度拆分为单字节时使用的掩码。
const GRPC_LENGTH_BYTE_MASK: UInt32 = 0xFF
// 请求关联标识的 protobuf 字段编号。
const PROTOBUF_REQUEST_ID_FIELD: UInt64 = 1
// 请求关联标识的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_REQUEST_ID_TAG: UInt64 = (PROTOBUF_REQUEST_ID_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_VARINT
// 请求元数据的 protobuf 字段编号。
const PROTOBUF_REQUEST_METADATA_FIELD: UInt64 = 2
// 请求元数据的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_REQUEST_METADATA_TAG: UInt64 = (PROTOBUF_REQUEST_METADATA_FIELD << PROTOBUF_WIRE_BITS) |
    PROTOBUF_WIRE_BYTES
// 请求参数体的 protobuf 字段编号。
const PROTOBUF_REQUEST_BODY_FIELD: UInt64 = 3
// 请求参数体的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_REQUEST_BODY_TAG: UInt64 = (PROTOBUF_REQUEST_BODY_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES
// 元数据业务路径的 protobuf 字段编号。
const PROTOBUF_METADATA_URI_FIELD: UInt64 = 3
// 元数据业务路径的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_METADATA_URI_TAG: UInt64 = (PROTOBUF_METADATA_URI_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES
// 元数据头映射的 protobuf 字段编号。
const PROTOBUF_METADATA_HEADERS_FIELD: UInt64 = 7
// 元数据头映射的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_METADATA_HEADERS_TAG: UInt64 = (PROTOBUF_METADATA_HEADERS_FIELD << PROTOBUF_WIRE_BITS) |
    PROTOBUF_WIRE_BYTES
// 映射条目的键的 protobuf 字段编号。
const PROTOBUF_MAP_KEY_FIELD: UInt64 = 1
// 映射条目的键的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_MAP_KEY_TAG: UInt64 = (PROTOBUF_MAP_KEY_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES
// 映射条目的值的 protobuf 字段编号。
const PROTOBUF_MAP_VALUE_FIELD: UInt64 = 2
// 映射条目的值的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_MAP_VALUE_TAG: UInt64 = (PROTOBUF_MAP_VALUE_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES
// 响应关联标识的 protobuf 字段编号。
const PROTOBUF_RESPONSE_ID_FIELD: UInt64 = 1
// 响应关联标识的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_RESPONSE_ID_TAG: UInt64 = (PROTOBUF_RESPONSE_ID_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_VARINT
// 响应应用状态的 protobuf 字段编号。
const PROTOBUF_RESPONSE_STATUS_FIELD: UInt64 = 2
// 响应应用状态的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_RESPONSE_STATUS_TAG: UInt64 = (PROTOBUF_RESPONSE_STATUS_FIELD << PROTOBUF_WIRE_BITS) |
    PROTOBUF_WIRE_VARINT
// 响应说明的 protobuf 字段编号。
const PROTOBUF_RESPONSE_MESSAGE_FIELD: UInt64 = 3
// 响应说明的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_RESPONSE_MESSAGE_TAG: UInt64 = (PROTOBUF_RESPONSE_MESSAGE_FIELD << PROTOBUF_WIRE_BITS) |
    PROTOBUF_WIRE_BYTES
// 响应数据的 protobuf 字段编号。
const PROTOBUF_RESPONSE_DATA_FIELD: UInt64 = 4
// 响应数据的字段标记，由字段编号和 wire type 推导。
const PROTOBUF_RESPONSE_DATA_TAG: UInt64 = (PROTOBUF_RESPONSE_DATA_FIELD << PROTOBUF_WIRE_BITS) | PROTOBUF_WIRE_BYTES
