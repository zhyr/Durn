package com.durn.mobile.asr

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * sherpa-onnx 中文量化模型（streaming zipformer zh 14M int8）的下载与完整性校验。
 *
 * 默认从 Hugging Face 国内镜像 hf-mirror.com 下载，失败回退 huggingface.co；
 * 每个文件下载到 `.part`，SHA-256 与内置哈希一致后才原子改名；全部通过写
 * `verified.1` 标记。之后 IME/语音页只按标记 + 文件大小判断，避免反复哈希 25MB。
 */
object AsrModelManager {
    const val MODEL_ID = "sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23"
    private const val REPO = "csukuangfj/$MODEL_ID"
    private const val MARKER = "verified.1"
    private const val PREFS = "durn_asr_model"
    private const val KEY_ENABLED = "model_enabled"

    private val BASES = listOf(
        "https://hf-mirror.com",
        "https://huggingface.co",
    )

    private data class Spec(val name: String, val size: Long, val sha256: String)

    private val specs = listOf(
        Spec(
            "encoder-epoch-99-avg-1.int8.onnx", 21621684L,
            "1c556ea57cec304e55ec4b72e52c1cc098bb01476ed7d90f3de939fe126487b1",
        ),
        Spec(
            "decoder-epoch-99-avg-1.int8.onnx", 1888682L,
            "22f123bb8cba9b38974b3df18a3f45e7081f4985ebb2e075d9f21f618c468bbf",
        ),
        Spec(
            "joiner-epoch-99-avg-1.int8.onnx", 1795562L,
            "a7cf9d82757bdcf786059454495a9ca95e4bd7347f72473fc08d794475c36169",
        ),
        Spec("tokens.txt", 48697L, "8b294db9045d6e5f94647f4c1eec1af4da143a75053c399611444b378ff966ac"),
    )

    data class Status(
        val ready: Boolean,
        val downloading: Boolean,
        val progress: Int,
        val detail: String,
        val modelDir: String,
        val enabled: Boolean,
        val downloadedBytes: Long,
        val totalBytes: Long,
    )

    private val lock = Any()

    @Volatile
    private var downloading = false
    @Volatile
    private var progress = 0

    fun modelDir(context: Context): File =
        File(File(context.filesDir, "asr"), MODEL_ID)

    fun fileNames(): List<String> = specs.map { it.name }

    /** 模型启用开关：关闭后语音输入/录音转写不再使用该模型（文件保留）。 */
    fun isEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ENABLED, true)

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    /** 已下载且大小匹配的文件字节数（用于模型管理页显示占用）。 */
    fun downloadedBytes(context: Context): Long {
        val dir = modelDir(context)
        return specs.sumOf { spec ->
            val f = File(dir, spec.name)
            if (f.exists()) f.length() else 0L
        }
    }

    fun totalBytes(): Long = specs.sumOf { it.size }

    /** 删除模型文件（含校验标记与半成品 .part），之后可重新下载。 */
    fun deleteModel(context: Context): Boolean {
        synchronized(lock) {
            if (downloading) return false
            val dir = modelDir(context)
            specs.forEach { spec ->
                File(dir, spec.name).delete()
                File(dir, "${spec.name}.part").delete()
            }
            File(dir, MARKER).delete()
            return true
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isReady(context: Context): Boolean {
        val dir = modelDir(context)
        if (!File(dir, MARKER).exists()) return false
        return specs.all { spec ->
            val f = File(dir, spec.name)
            f.exists() && f.length() == spec.size
        }
    }

    fun status(context: Context): Status {
        val ready = isReady(context)
        val enabled = isEnabled(context)
        val detail = when {
            ready && !enabled -> "已停用 · 模型文件保留，可在模型管理中重新启用"
            ready -> "已就绪 · 14M 中文量化模型 · 完全本地推理"
            downloading -> "下载中 $progress% · 约 25MB"
            else -> "未下载 · 约 25MB · 仅首次需要联网"
        }
        return Status(
            ready, downloading, progress, detail, modelDir(context).absolutePath,
            enabled, downloadedBytes(context), totalBytes(),
        )
    }

    /** 阻塞式确保模型可用（在后台线程调用）。失败返回 false 并回传用户可读原因。 */
    fun ensure(context: Context, onProgress: (Int, String) -> Unit): Pair<Boolean, String> {
        if (isReady(context)) return true to "模型已就绪"
        synchronized(lock) {
            if (isReady(context)) return true to "模型已就绪"
            if (downloading) return false to "模型正在下载，请稍候"
            downloading = true
            progress = 0
        }
        val dir = modelDir(context)
        if (!dir.exists() && !dir.mkdirs()) {
            finish()
            return false to "无法创建模型目录：${dir.absolutePath}"
        }
        val totalBytes = specs.sumOf { it.size }
        var completedBytes = 0L
        try {
            for (spec in specs) {
                val target = File(dir, spec.name)
                if (target.exists() && target.length() == spec.size) {
                    completedBytes += spec.size
                    report(completedBytes, totalBytes, onProgress, spec.name)
                    continue
                }
                val ok = downloadWithRetry(spec, target, completedBytes, totalBytes, onProgress)
                if (!ok.first) {
                    finish()
                    return false to ok.second
                }
                completedBytes += spec.size
                report(completedBytes, totalBytes, onProgress, spec.name)
            }
            File(dir, MARKER).writeText(
                "model=$MODEL_ID\nverifiedAt=${System.currentTimeMillis()}\n",
            )
            progress = 100
            finish()
            onProgress(100, "模型下载完成")
            return true to "模型下载完成（$MODEL_ID）"
        } catch (e: Exception) {
            finish()
            return false to "模型准备失败：${e.message ?: e.javaClass.simpleName}"
        }
    }

    private fun downloadWithRetry(
        spec: Spec,
        target: File,
        completedBytes: Long,
        totalBytes: Long,
        onProgress: (Int, String) -> Unit,
    ): Pair<Boolean, String> {
        var lastError = "未知错误"
        for (base in BASES) {
            for (attempt in 1..3) {
                val tmp = File(target.parentFile, "${spec.name}.part")
                if (tmp.exists()) tmp.delete()
                try {
                    download("$base/$REPO/resolve/main/${spec.name}", spec, tmp, completedBytes, totalBytes, onProgress)
                    val digest = sha256(tmp)
                    if (!digest.equals(spec.sha256, ignoreCase = true)) {
                        lastError = "${spec.name} 校验失败（SHA-256 不匹配）"
                        tmp.delete()
                        continue
                    }
                    if (!tmp.renameTo(target)) {
                        lastError = "${spec.name} 写入失败"
                        tmp.delete()
                        continue
                    }
                    return true to "ok"
                } catch (e: Exception) {
                    lastError = e.message ?: e.javaClass.simpleName
                    tmp.delete()
                    // 单次失败后短暂退避，再换镜像/重试。
                    try {
                        Thread.sleep(600L * attempt)
                    } catch (_: InterruptedException) {
                        return false to "下载被中断"
                    }
                }
            }
        }
        return false to "下载 ${spec.name} 失败：$lastError。请检查网络后重试"
    }

    private fun download(
        url: String,
        spec: Spec,
        tmp: File,
        completedBytes: Long,
        totalBytes: Long,
        onProgress: (Int, String) -> Unit,
    ) {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", "Durn-Android/1.0")
        }
        try {
            val code = connection.responseCode
            if (code !in 200..299) throw IOException("HTTP $code")
            val length = connection.contentLengthLong.takeIf { it > 0 } ?: spec.size
            FileOutputStream(tmp).use { out ->
                connection.inputStream.use { input ->
                    val buffer = ByteArray(64 * 1024)
                    var written = 0L
                    var lastReported = -1
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        written += read
                        val percent = ((completedBytes + written) * 100 / totalBytes).toInt()
                        if (percent != lastReported) {
                            lastReported = percent
                            report(completedBytes + written, totalBytes, onProgress, spec.name)
                        }
                    }
                }
                out.fd.sync()
            }
            if (length > 0 && tmp.length() != length) {
                throw IOException("文件长度不符：${tmp.length()} != $length")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun report(
        done: Long,
        total: Long,
        onProgress: (Int, String) -> Unit,
        name: String,
    ) {
        val percent = if (total <= 0) 0 else (done * 100 / total).toInt().coerceIn(0, 100)
        progress = percent
        onProgress(percent, "下载 $name · $percent%")
    }

    private fun finish() {
        synchronized(lock) { downloading = false }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
