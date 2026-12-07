package com.durn.sync

import java.math.BigDecimal

/**
 * 复刻 Swift 的 `String(Double)` / `\(double)` 字符串插值，用于 checksum seed 的逐字节兼容。
 *
 * Swift 规则（由 mobile/fixtures/protocol-vectors.json 的 double_samples 锁死）：
 * - 非零且 |v| < 1e-4 或 |v| >= 1e16 时用科学计数法：小写 e、必带符号、指数至少两位（"1e-05"、"1e+16"）。
 * - 否则定点：最短往返数字；整数值必带 ".0"（"5.0"、"1700000000.0"、"9007199254740992.0"）。
 * - 负零 "-0.0"、零 "0.0"。
 *
 * 与 Kotlin/Java 默认 toString 的关键差异：Java 对 1700000000.0 输出 "1.7E9"，
 * Swift 输出 "1700000000.0"，checksum 必须匹配 Swift。
 */
internal object SwiftDoubleFormat {

    fun format(value: Double): String {
        if (value.isNaN()) return "nan"
        if (value.isInfinite()) return if (value < 0) "-inf" else "inf"
        if (value == 0.0) return if (value == -0.0 && java.lang.Double.doubleToRawLongBits(value) < 0) "-0.0" else "0.0"

        val abs = kotlin.math.abs(value)
        return if (abs < 1e-4 || abs >= 1e16) {
            formatScientific(value)
        } else {
            formatFixed(value)
        }
    }

    private fun formatFixed(value: Double): String {
        // BigDecimal.valueOf(double) = 最短往返表示；stripTrailingZeros 去掉
        // Double.toString 科学计数尾数带入的尾随零（如 1.0E-4 → 0.00010 → 0.0001），
        // toPlainString 强制定点输出。
        var s = BigDecimal.valueOf(value).stripTrailingZeros().toPlainString()
        if (s.indexOf('.') < 0) s += ".0" // 整数值补 ".0"，与 Swift 一致
        return s
    }

    private fun formatScientific(value: Double): String {
        // Java Double.toString 在该值域一定是科学计数法："<mantissa>E<exp>"。
        val j = value.toString()
        val eIdx = j.indexOf('E')
        var mantissa = j.substring(0, eIdx)
        val exp = j.substring(eIdx + 1).toInt()
        // Java 整数尾数强制带 ".0"（如 "1.0E-5"），Swift 省略 → "1e-05"。
        if (mantissa.endsWith(".0")) mantissa = mantissa.dropLast(2)
        val sign = if (exp >= 0) "+" else "-"
        val expStr = sign + kotlin.math.abs(exp).toString().padStart(2, '0')
        return "${mantissa}e${expStr}"
    }
}

internal fun Double.swiftString(): String = SwiftDoubleFormat.format(this)
