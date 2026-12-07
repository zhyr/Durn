package com.durn.mobile.air

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

/**
 * 隔空传送的共享工具：文件分块元数据（与桌面 `FileTransferMeta` 同构）、
 * SHA-256、下载目录落盘。手机与桌面使用同一套 note JSON，无需新增 message kind。
 */
object AirTransfer {
    const val CHUNK_BYTES = 512 * 1024

    data class FileMeta(
        val name: String,
        val size: Long,
        val transferID: String,
        val index: Int,
        val count: Int,
    ) {
        fun toJson(): String = JSONObject().apply {
            put("type", "file")
            put("name", name)
            put("size", size)
            put("transferID", transferID)
            put("index", index)
            put("count", count)
        }.toString()

        companion object {
            /** note 不是 JSON 或 type != file 时返回 null（文本传送走纯字符串 note）。 */
            fun parse(note: String?): FileMeta? {
                if (note == null || !note.trimStart().startsWith("{")) return null
                return runCatching {
                    val o = JSONObject(note)
                    if (o.optString("type") != "file") return null
                    val name = o.optString("name", "")
                    val transferID = o.optString("transferID", "")
                    if (name.isEmpty() || transferID.isEmpty()) return null
                    FileMeta(
                        name = name,
                        size = o.optLong("size", 0L),
                        transferID = transferID,
                        index = o.optInt("index", 0),
                        count = o.optInt("count", 0),
                    )
                }.getOrNull()
            }
        }
    }

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    fun outgoingDir(context: Context): File =
        File(context.cacheDir, "air-out").apply { mkdirs() }

    fun incomingDir(context: Context): File =
        File(context.cacheDir, "air-in").apply { mkdirs() }

    /** 收到完整文件后延迟确认用：先落到缓存。 */
    fun writeIncoming(context: Context, transferID: String, name: String, data: ByteArray): File {
        val file = File(incomingDir(context), "${transferID}_${sanitize(name)}")
        file.writeBytes(data)
        return file
    }

    /**
     * 保存到系统下载目录 `Download/Durn/`（MediaStore，无需存储权限）。
     * 返回展示路径与落盘后的 SHA-256。
     */
    fun saveToDownloads(context: Context, source: File, name: String): Pair<String, String> {
        val safeName = sanitize(name)
        val resolver = context.contentResolver
        val mime = mimeFor(safeName)
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, uniqueName(context, safeName))
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(
                MediaStore.Downloads.RELATIVE_PATH,
                Environment.DIRECTORY_DOWNLOADS + "/Durn",
            )
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("无法在下载目录创建文件")
        try {
            resolver.openOutputStream(uri)?.use { out ->
                source.inputStream().use { it.copyTo(out) }
            } ?: throw IllegalStateException("无法写入下载目录")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "Download/Durn/${displayName(context, uri) ?: safeName}" to sha256(source)
        } catch (e: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw e
        }
    }

    private fun displayName(context: Context, uri: Uri): String? {
        context.contentResolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) return c.getString(0) }
        return null
    }

    /** MediaStore 自动去重后缀，这里只做文件名安全检查。 */
    private fun uniqueName(context: Context, name: String): String = name

    fun sanitize(name: String): String {
        val base = name.substringAfterLast('/').substringAfterLast('\\')
        val cleaned = base.replace(Regex("[\\u0000-\\u001f<>:\"|?*]"), "_").trim()
        return cleaned.ifEmpty { "durn-transfer.bin" }
    }

    private fun mimeFor(name: String): String = when (name.substringAfterLast('.', "").lowercase()) {
        "txt", "md" -> "text/plain"
        "json" -> "application/json"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "pdf" -> "application/pdf"
        "zip" -> "application/zip"
        else -> "application/octet-stream"
    }
}
