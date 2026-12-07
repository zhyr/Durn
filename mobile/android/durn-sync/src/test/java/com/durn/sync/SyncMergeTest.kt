package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * TR-4.3 合并语义证据：Kotlin `SyncMerge` 与桌面端 `SyncMerge.swift` 行为一致。
 * 关键断言：远端仅在明显更新（> tolerance 1.0s）时覆盖；
 * 同窗冲突保留两份并派生 `<id>#remote-<deviceID 前 8 位>`，绝不静默覆盖。
 */
class SyncMergeTest {

    private val desktop = "40BBA589-E113-4C0D-A7B7-570F385A4967"
    private val phone = "a3b971c9-ed13-4bc3-a445-6aeb1503ab27"

    private fun record(
        id: String,
        content: String,
        updatedAt: Double,
        deviceID: String = desktop,
        deleted: Boolean = false,
    ) = SyncRecord(
        id = id,
        scope = SyncScopes.PHRASES,
        content = content,
        updatedAt = updatedAt,
        deviceID = deviceID,
        deleted = deleted,
    )

    @Test
    fun new_remote_record_is_applied() {
        val result = SyncMerge.merge(
            local = emptyList(),
            remote = listOf(record("phrase:1", """{"title":"督办"}""", 100.0)),
        )
        assertEquals(1, result.merged.size)
        assertEquals(1, result.appliedRemote)
        assertEquals(0, result.keptLocal)
        assertTrue(result.conflicts.isEmpty())
    }

    @Test
    fun same_content_keeps_the_newer_copy_without_conflict() {
        val local = record("phrase:1", "same", 100.0)
        val remote = record("phrase:1", "same", 101.0, deviceID = phone)
        val result = SyncMerge.merge(listOf(local), listOf(remote))
        assertEquals(1, result.merged.size)
        assertEquals(101.0, result.merged[0].updatedAt, 0.0)
        assertTrue(result.conflicts.isEmpty())
        assertEquals(0, result.appliedRemote)
        assertEquals(1, result.keptLocal)
    }

    @Test
    fun remote_newer_beyond_tolerance_overwrites() {
        val local = record("phrase:1", "old", 100.0)
        val remote = record("phrase:1", "new", 102.5, deviceID = phone)
        val result = SyncMerge.merge(listOf(local), listOf(remote))
        assertEquals("new", result.merged.single().content)
        assertEquals(1, result.appliedRemote)
        assertTrue(result.conflicts.isEmpty())
    }

    @Test
    fun same_window_edit_creates_remote_conflict_record() {
        val local = record("phrase:1", "phone-edit", 100.4)
        val remote = record("phrase:1", "desktop-edit", 100.9, deviceID = phone)
        val result = SyncMerge.merge(listOf(local), listOf(remote))

        // 原记录保留本地版本，远端另存一份派生 ID —— 两份都在，绝不覆盖。
        assertEquals(2, result.merged.size)
        val original = result.merged.first { it.id == "phrase:1" }
        val derived = result.merged.first { it.id == "phrase:1#remote-a3b971c9" }
        assertEquals("phone-edit", original.content)
        assertEquals("desktop-edit", derived.content)
        assertEquals(0, result.appliedRemote)
        assertEquals(1, result.keptLocal)
        assertEquals(1, result.conflicts.size)
        assertEquals("phrase:1", result.conflicts[0].id)
        assertNotNull(result.conflicts[0].local)
    }

    @Test
    fun remote_older_conflicting_edit_also_keeps_two_copies() {
        val local = record("phrase:1", "phone-later-edit", 200.0)
        val remote = record("phrase:1", "desktop-earlier-edit", 100.0)
        val result = SyncMerge.merge(listOf(local), listOf(remote))
        assertEquals(2, result.merged.size)
        assertEquals(1, result.conflicts.size)
        // 本地保持原 ID，远端使用派生 ID
        assertEquals("phone-later-edit", result.merged.first { it.id == "phrase:1" }.content)
        assertTrue(result.merged.any { it.id == "phrase:1#remote-40BBA589" })
    }

    @Test
    fun remote_tombstone_newer_beyond_tolerance_deletes() {
        val local = record("phrase:1", "x", 100.0)
        val remote = record("phrase:1", "x", 103.0, deviceID = phone, deleted = true)
        val result = SyncMerge.merge(listOf(local), listOf(remote))
        assertEquals(1, result.merged.size)
        assertTrue(result.merged[0].deleted)
        assertEquals(1, result.appliedRemote)
    }

    @Test
    fun local_tombstone_wins_within_tolerance() {
        val local = record("phrase:1", "x", 100.0, deleted = true)
        val remote = record("phrase:1", "y", 100.5, deviceID = phone)
        val result = SyncMerge.merge(listOf(local), listOf(remote))
        assertEquals(1, result.merged.size)
        assertTrue(result.merged[0].deleted)
        assertEquals(1, result.keptLocal)
        assertTrue(result.conflicts.isEmpty())
    }

    @Test
    fun merged_output_is_sorted_by_id() {
        val result = SyncMerge.merge(
            local = listOf(record("b", "1", 1.0)),
            remote = listOf(record("a", "2", 1.0), record("c", "3", 1.0)),
        )
        assertEquals(listOf("a", "b", "c"), result.merged.map { it.id })
        assertNull(result.merged.firstOrNull { it.content.isEmpty() })
    }
}
