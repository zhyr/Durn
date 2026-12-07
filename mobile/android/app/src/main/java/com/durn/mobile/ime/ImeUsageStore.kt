package com.durn.mobile.ime

import android.content.Context

/**
 * 键盘本地使用频次：用户每次选词/短语上屏后 +1，用于候选排序（FR-4.4）。
 * 与桌面同步的 frequency/weight 叠加，不修改同步语料本身。
 */
object ImeUsageStore {
    private const val PREFS = "durn_ime_usage"
    private const val MAX_ENTRIES = 500

    fun counts(context: Context): Map<String, Int> {
        val all = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE).all
        return all.mapNotNull { (key, value) -> (value as? Int)?.let { key to it } }.toMap()
    }

    fun bump(context: Context, text: String) {
        if (text.isBlank()) return
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val next = prefs.getInt(text, 0) + 1
        val editor = prefs.edit().putInt(text, next)
        if (prefs.all.size >= MAX_ENTRIES) {
            // 清理低频条目，避免无限膨胀；保留当前这次提交。
            prefs.all.entries
                .filter { it.key != text }
                .sortedBy { (it.value as? Int) ?: 0 }
                .take((MAX_ENTRIES / 5).coerceAtLeast(1))
                .forEach { editor.remove(it.key) }
        }
        editor.apply()
    }
}
