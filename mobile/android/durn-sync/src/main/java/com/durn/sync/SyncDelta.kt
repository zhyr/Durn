package com.durn.sync

import java.security.MessageDigest

/**
 * 记录级同步的内容指纹。
 *
 * 只要一条记录的任一影响合并语义的字段（内容、更新时间、删除标记）变化，
 * 指纹就必须变化；没有变化则保持稳定，用于发送端按设备计算增量。
 * 指纹只在本机计算并保存，不上线传输，也不包含任何明文内容。
 */
object SyncFingerprint {
    fun of(record: SyncRecord): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(record.id.toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(record.scope.toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(record.updatedAt.toString().toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(if (record.deleted) 1 else 0)
        digest.update(record.content.toByteArray(Charsets.UTF_8))
        return digest.digest().toHex()
    }

    private fun ByteArray.toHex(): String {
        val chars = CharArray(size * 2)
        val digits = "0123456789abcdef"
        for (i in indices) {
            val v = this[i].toInt() and 0xff
            chars[i * 2] = digits[v ushr 4]
            chars[i * 2 + 1] = digits[v and 0x0f]
        }
        return String(chars)
    }
}

/** 一次同步的发送计划：完整记录列表 + 按上限切好的分页。 */
data class SyncDeltaPlan(
    val records: List<SyncRecord>,
    val pages: List<List<SyncRecord>>,
    val full: Boolean,
) {
    val isEmpty: Boolean get() = records.isEmpty()
}

/**
 * 增量同步规划器（纯 JVM，便于单测）。
 *
 * - 游标为空时视为第一次同步，发送全量；之后只发送指纹变化的记录。
 * - 删除同样通过记录本身（deleted=true，即墓碑）发送，调用方必须把已删除记录传入。
 * - 单页记录数有上限，避免一次推送几万条把手机或桌面卡死。
 */
object SyncDeltaPlanner {
    const val MAX_RECORDS_PER_PAGE = 200

    fun plan(
        local: List<SyncRecord>,
        cursor: Map<String, String>,
        maxPerPage: Int = MAX_RECORDS_PER_PAGE,
    ): SyncDeltaPlan {
        val full = cursor.isEmpty()
        val selected = if (full) {
            local
        } else {
            local.filter { cursor[it.id] != SyncFingerprint.of(it) }
        }
        val size = maxPerPage.coerceAtLeast(1)
        val pages = if (selected.isEmpty()) emptyList() else selected.chunked(size)
        return SyncDeltaPlan(records = selected, pages = pages, full = full)
    }

    /** 记录已成功交给传输层后，把它们的指纹写入游标。 */
    fun advance(cursor: MutableMap<String, String>, records: List<SyncRecord>) {
        for (record in records) cursor[record.id] = SyncFingerprint.of(record)
    }
}
