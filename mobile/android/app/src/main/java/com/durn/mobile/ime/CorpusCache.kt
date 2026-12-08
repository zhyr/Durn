package com.durn.mobile.ime

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

/**
 * 语料解析结果的二进制落盘缓存，按内容签名（CorpusStore revision）校验。
 * 目的：避免每次进程启动逐条 JSONObject 解析同步语料（真机约 600ms 首键开销）。
 * 纯 File 操作、无 Android 依赖，便于 JVM 单测。
 */
internal object CorpusCache {
    private const val VERSION = 2
    private const val MAX_ENTRIES = 2_000_000

    /**
     * 单条语料：
     *  - kind=TYPE_WORD：s1=词, s2=读音, s3=简拼, d1=weight, i1=frequency
     *  - kind=TYPE_PHRASE：s1=标题, s2=内容, s3=触发码, d1=0.0, i1=usageCount
     */
    data class Entry(
        val kind: Int,
        val s1: String,
        val s2: String,
        val s3: String,
        val d1: Double,
        val i1: Int,
    )

    /** 命中且签名一致才返回；文件缺失/版本不符/损坏/签名变化一律返回 null。 */
    fun load(file: File, signature: Int): List<Entry>? {
        if (!file.exists()) return null
        return runCatching {
            DataInputStream(BufferedInputStream(FileInputStream(file))).use { input ->
                if (input.readInt() != VERSION) return null
                if (input.readInt() != signature) return null
                val n = input.readInt()
                if (n < 0 || n > MAX_ENTRIES) return null
                val list = ArrayList<Entry>(n)
                repeat(n) {
                    val kind = input.readByte().toInt()
                    val s1 = input.readUTF()
                    val s2 = input.readUTF()
                    val s3 = input.readUTF()
                    val d1 = input.readDouble()
                    val i1 = input.readInt()
                    list.add(Entry(kind, s1, s2, s3, d1, i1))
                }
                list
            }
        }.getOrNull()
    }

    /** 先写临时文件再原子改名，避免写一半被读到。 */
    fun save(file: File, signature: Int, entries: List<Entry>): Boolean {
        return runCatching {
            val tmp = File(file.parentFile, file.name + ".tmp")
            DataOutputStream(BufferedOutputStream(FileOutputStream(tmp))).use { out ->
                out.writeInt(VERSION)
                out.writeInt(signature)
                out.writeInt(entries.size)
                for (e in entries) {
                    out.writeByte(e.kind)
                    out.writeUTF(e.s1)
                    out.writeUTF(e.s2)
                    out.writeUTF(e.s3)
                    out.writeDouble(e.d1)
                    out.writeInt(e.i1)
                }
            }
            tmp.renameTo(file)
        }.getOrDefault(false)
    }
}
