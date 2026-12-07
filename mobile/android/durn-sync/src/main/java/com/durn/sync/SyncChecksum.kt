package com.durn.sync

/**
 * FNV-1a 64 位校验，与桌面端 Sources/DurnSync/SyncModels.swift 的 SyncChecksum 字节级一致。
 * checksum 用于信封 isValid 强校验，必须逐字节匹配。
 */
object SyncChecksum {
    private const val OFFSET_BASIS: ULong = 0xcbf29ce484222325uL
    private const val PRIME: ULong = 0x100000001b3uL

    fun fnv(data: ByteArray): ULong {
        var hash = OFFSET_BASIS
        for (b in data) {
            hash = hash xor b.toUByte().toULong()
            hash *= PRIME // ULong 乘法自动按 2^64 取模，等价 Swift 的 &*
        }
        return hash
    }

    fun fnv(text: String): ULong = fnv(text.encodeToByteArray())

    /**
     * 与 Swift `SyncChecksum.compute` 一致：
     * seed = "<kind>|<deviceID>|<timestamp>|<scopes逗号连接(不排序)>|<note>"
     *        + 每条记录 "|<id>:<updatedAt>:<fnv(content)十进制>"
     * 注意：这里 scopes 不排序（canonicalPayload 里才排序），与桌面实现严格对齐。
     */
    fun compute(
        kind: String,
        deviceID: String,
        records: List<SyncRecord>,
        scopes: List<String>,
        note: String?,
        timestamp: Double,
    ): ULong {
        val sb = StringBuilder()
        sb.append(kind).append('|')
            .append(deviceID).append('|')
            .append(timestamp.swiftString()).append('|')
            .append(scopes.joinToString(",")).append('|')
            .append(note ?: "")
        for (r in records) {
            sb.append('|').append(r.id).append(':')
                .append(r.updatedAt.swiftString()).append(':')
                .append(fnv(r.content).toString())
        }
        return fnv(sb.toString().encodeToByteArray())
    }
}
