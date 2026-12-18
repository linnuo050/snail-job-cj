package snailjob

import std.collection.HashMap
import std.convert.Parsable
import stdx.encoding.json.{JsonArray, JsonInt, JsonNull, JsonObject, JsonString, JsonValue}

/**
 * 由字段元组构建 JSON 对象，供日志和协议统一编码。
 * @param fields 协议字段名称和值的集合。
 */
func jsonObject(fields: Array<(String, JsonValue)>): JsonObject {
    // values：JSON 字段名称到值的构建映射。
    let values = HashMap<String, JsonValue>()
    // key：当前 JSON 对象成员的键。
    // value：写入构建结果的字段值。
    for ((key, value) in fields) {
        values[key] = value
    }
    return JsonObject(values)
}

/**
 * 要求输入是 JSON 对象，类型不匹配时抛出异常。
 * @param value 需要校验并转换为对象的 JSON 值。
 * @throws IllegalArgumentException 输入 JSON 不是对象类型。
 */
func objectValue(value: JsonValue): JsonObject {
    return (value as JsonObject) ?? throw IllegalArgumentException("Expected a JSON object")
}

/**
 * 读取字符串字段，缺失或 null 时使用默认值，其他类型拒绝。
 * @param value 包含待读取字段的 JSON 对象。
 * @param name 从 JSON 对象读取的目标字段名称。
 * @param fallback 字段缺失或值为 null 时使用的默认值。
 * @throws IllegalArgumentException 字段既非字符串也非空值。
 */
func textField(value: JsonObject, name: String, fallback!: String = ""): String {
    return match (value.get(name)) {
        // v：已经确认具体 JSON 类型的字段值。
        case Some(v: JsonString) => v.getValue()
        case Some(_: JsonNull) | None => fallback
        case _ => throw IllegalArgumentException("Expected string field: ${name}")
    }
}

/**
 * 读取 64 位整数字段，兼容十进制字符串，缺失或 null 时用默认值。
 * @param value 包含待读取字段的 JSON 对象。
 * @param name 从 JSON 对象读取的目标字段名称。
 * @param fallback 字段缺失或值为 null 时使用的默认值。
 * @throws IllegalArgumentException 字段不是整数、整数字符串或空值，或数值越界。
 */
func numberField(value: JsonObject, name: String, fallback!: Int64 = 0): Int64 {
    return match (value.get(name)) {
        // v：已经确认具体 JSON 类型的字段值。
        case Some(v: JsonInt) => v.getValue()
        // v：已经确认具体 JSON 类型的字段值。
        case Some(v: JsonString) => Int64.parse(v.getValue())
        case Some(_: JsonNull) | None => fallback
        case _ => throw IllegalArgumentException("Expected integer field: ${name}")
    }
}

/**
 * 按结构比较 JSON，对象成员顺序不影响去重身份，数组顺序仍有意义。
 * @param left JSON 语义比较的左侧输入。
 * @param right JSON 语义比较的右侧输入。
 */
func sameJson(left: JsonValue, right: JsonValue): Bool {
    // a：左侧 JSON 输入按当前容器类型转换后的值。
    if (let Some(a) <- (left as JsonObject)) {
        // b：右侧 JSON 输入转换到与左侧相同类型后的结果。
        let b = (right as JsonObject) ?? return false
        if (a.getFields().size != b.getFields().size) {
            return false
        }
        // key：当前 JSON 对象成员的键。
        // value：左侧对象中待与右侧同名字段比较的值。
        for ((key, value) in a.getFields()) {
            // other：右侧对象中同名成员的 JSON 值。
            let other = b.get(key) ?? return false
            if (!sameJson(value, other)) {
                return false
            }
        }
        return true
    }
    // a：左侧 JSON 输入按当前容器类型转换后的值。
    if (let Some(a) <- (left as JsonArray)) {
        // b：右侧 JSON 输入转换到与左侧相同类型后的结果。
        let b = (right as JsonArray) ?? return false
        if (a.size() != b.size()) {
            return false
        }
        // index：当前集合元素或队列位置的索引。
        for (index in 0..a.size()) {
            if (!sameJson(a[index], b[index])) {
                return false
            }
        }
        return true
    }
    return left.toJsonString() == right.toJsonString()
}
