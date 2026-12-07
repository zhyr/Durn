package com.durn.sync

/**
 * 设备串码，与桌面端 Sources/DurnSync/DeviceIdentity.swift 的 DeviceCode 逐字符一致。
 * 串码用于人机配对；真正的信任凭证是 PairSecurity 派生的共享密钥。
 */
object DeviceCode {
    private const val ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ" // 去掉 0/1/I/O 易混淆字符
    private const val GOLDEN: ULong = 0x9e3779b97f4a7c15uL

    /** 由 seed 确定性生成 "DURN-XXXX-XXXX"，两侧同 seed 得同结果。 */
    fun generate(seed: String): String {
        var hash = SyncChecksum.fnv(seed)
        val chars = CharArray(8)
        for (i in 0 until 8) {
            chars[i] = ALPHABET[(hash % 32uL).toInt()]
            hash = (hash / 32uL) xor (hash shl 13) xor GOLDEN
        }
        val body = String(chars)
        return "DURN-${body.substring(0, 4)}-${body.substring(4)}"
    }

    fun normalize(raw: String): String =
        raw.uppercase().filter { it.isLetterOrDigit() }

    /** 桌面端 String(format:"%016llx", fnv)：16 位小写十六进制，不足前补零。 */
    fun digest(raw: String): String =
        SyncChecksum.fnv(normalize(raw)).toString(16).padStart(16, '0')

    fun isValid(raw: String): Boolean {
        val n = normalize(raw)
        return n.startsWith("DURN") && n.length == 12
    }
}
