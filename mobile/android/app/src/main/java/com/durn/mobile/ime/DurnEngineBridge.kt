package com.durn.mobile.ime

/**
 * 桌面端 C++17 输入内核的 Kotlin 封装（JNI）。
 *
 * 与桌面共用同一份 durn_engine.cpp：支持音节切分、整串组词（如 zuizhongyao → 最重要）、
 * 词频排序与选词学习。所有调用由 [ImeLexicon] 串行化。
 */
internal object DurnEngineBridge {
    init {
        System.loadLibrary("durnengine")
    }

    external fun nativeCreate(dictPath: String): Long

    /** 直接 mmap APK 内未压缩 asset（openFd 的 fd/offset/length），免去词典复制。 */
    external fun nativeCreateFd(fd: Int, offset: Long, length: Long): Long
    external fun nativeDestroy(handle: Long)
    external fun nativeLastError(): String
    external fun nativeVersion(): String
    external fun nativeEntryCount(handle: Long): Int

    /** 返回 String[n][6]：word, reading, type, strategy, score, frequency。 */
    external fun nativeQuery(handle: Long, input: String, limit: Int): Array<Array<String>>?

    external fun nativeLearn(handle: Long, word: String)
    external fun nativeAddEntry(
        handle: Long,
        word: String,
        reading: String,
        abbrev: String?,
        frequency: Int,
        type: Int,
    ): Int

    /** 批量注入：一次 JNI 往返注入整批，abbrevs 可含 null（按音节首字母自动生成）。 */
    external fun nativeAddEntries(
        handle: Long,
        words: Array<String>,
        readings: Array<String>,
        abbrevs: Array<String?>,
        frequencies: IntArray,
        types: IntArray,
    ): Int

    external fun nativeClearUserEntries(handle: Long)
    external fun nativeLoadUserFreq(handle: Long, path: String): Int
    external fun nativeSaveUserFreq(handle: Long, path: String): Int
    external fun nativeSplit(input: String): String
}
