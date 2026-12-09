package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 日志保留策略回归：超过 7 天必须真正被裁掉，且总条数有上限。
 */
class SyncEventLogPolicyTest {

    private val dayMs = 24L * 60L * 60L * 1000L

    private fun entry(id: String, timeMs: Long) = SyncLogEntry(
        id = id,
        timeMs = timeMs,
        kind = SyncLogKind.SYNC,
        deviceID = "device",
        deviceName = "测试设备",
        result = SyncLogResult.SUCCESS,
        reason = "ok",
    )

    @Test
    fun drops_entries_older_than_seven_days_but_keeps_boundary() {
        val now = 10 * dayMs
        val entries = listOf(
            entry("8天前", now - 8 * dayMs),
            entry("恰好7天", now - 7 * dayMs),
            entry("1小时前", now - 60 * 60 * 1000L),
        )
        val pruned = SyncLogPolicy.prune(entries, now)
        assertEquals(listOf("1小时前", "恰好7天"), pruned.map { it.id })
    }

    @Test
    fun caps_total_entries_keeping_newest() {
        val now = 100 * dayMs
        val entries = (1..10).map { entry("e$it", now - it * 1000L) }
        val pruned = SyncLogPolicy.prune(entries, now, maxEntries = 4)
        assertEquals(4, pruned.size)
        assertEquals(listOf("e1", "e2", "e3", "e4"), pruned.map { it.id })
    }

    @Test
    fun append_prunes_expired_records_on_write() {
        val now = 20 * dayMs
        val existing = listOf(entry("过期", now - 8 * dayMs))
        val next = SyncLogPolicy.append(existing, entry("新记录", now), now)
        assertTrue(next.none { it.id == "过期" })
        assertEquals(listOf("新记录"), next.map { it.id })
    }

    @Test
    fun result_is_newest_first() {
        val now = 10 * dayMs
        val entries = listOf(
            entry("较早", now - 2 * dayMs),
            entry("最新", now - 1000L),
            entry("中间", now - dayMs),
        )
        assertEquals(listOf("最新", "中间", "较早"), SyncLogPolicy.prune(entries, now).map { it.id })
    }
}
