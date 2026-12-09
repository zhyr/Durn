package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 记录级增量同步回归：指纹变化、墓碑、分页上限与游标推进。
 */
class SyncDeltaTest {

    private fun record(
        id: String,
        content: String = "内容-$id",
        updatedAt: Double = 100.0,
        deleted: Boolean = false,
    ) = SyncRecord(
        id = id,
        scope = SyncScopes.PHRASES,
        content = content,
        updatedAt = updatedAt,
        deviceID = "phone",
        deleted = deleted,
    )

    @Test
    fun fingerprint_changes_with_content_time_or_tombstone() {
        val base = record("r1")
        assertNotEquals(base, base.copy(content = "新内容"))
        assertNotEquals(SyncFingerprint.of(base), SyncFingerprint.of(base.copy(content = "新内容")))
        assertNotEquals(SyncFingerprint.of(base), SyncFingerprint.of(base.copy(updatedAt = 101.0)))
        assertNotEquals(SyncFingerprint.of(base), SyncFingerprint.of(base.copy(deleted = true)))
        assertEquals(SyncFingerprint.of(base), SyncFingerprint.of(base.copy()))
    }

    @Test
    fun first_plan_is_full_and_respects_page_cap() {
        val local = (1..450).map { record("r$it") }
        val plan = SyncDeltaPlanner.plan(local, emptyMap(), maxPerPage = 200)
        assertTrue(plan.full)
        assertEquals(450, plan.records.size)
        assertEquals(listOf(200, 200, 50), plan.pages.map { it.size })
    }

    @Test
    fun later_plan_only_includes_changed_new_and_tombstones() {
        val a = record("a")
        val b = record("b")
        val c = record("c")
        val cursor = mutableMapOf<String, String>()
        SyncDeltaPlanner.advance(cursor, listOf(a, b, c))

        val changed = b.copy(content = "改过", updatedAt = 200.0)
        val tombstone = c.copy(deleted = true, updatedAt = 300.0)
        val fresh = record("d")
        val plan = SyncDeltaPlanner.plan(listOf(a, changed, tombstone, fresh), cursor)

        assertFalse(plan.full)
        assertEquals(listOf("b", "c", "d"), plan.records.map { it.id })
        assertTrue(plan.records.single { it.id == "c" }.deleted)
        assertEquals("少量变更应合并为一页", 1, plan.pages.size)
    }

    @Test
    fun advance_marks_sent_records_and_next_plan_is_empty() {
        val local = listOf(record("a"), record("b"))
        val cursor = mutableMapOf<String, String>()
        val first = SyncDeltaPlanner.plan(local, cursor)
        assertTrue(first.full)

        SyncDeltaPlanner.advance(cursor, first.records)
        val second = SyncDeltaPlanner.plan(local, cursor)
        assertTrue(second.isEmpty)
        assertTrue(second.pages.isEmpty())
        assertFalse(second.full)
    }

    @Test
    fun no_change_does_not_produce_any_page() {
        val local = listOf(record("a"))
        val cursor = mutableMapOf<String, String>()
        SyncDeltaPlanner.advance(cursor, local)
        val plan = SyncDeltaPlanner.plan(local, cursor)
        assertTrue(plan.isEmpty)
        assertEquals(0, plan.pages.size)
    }

    @Test
    fun log_summary_reports_count_duration_and_mode() {
        assertEquals(
            "增量同步 12 条，耗时 8ms",
            SyncLogSummary.sync(12, 8, incremental = true),
        )
        assertEquals(
            "自动全量同步 300 条，耗时 45ms",
            SyncLogSummary.sync(300, 45, incremental = false, auto = true),
        )
    }
}
