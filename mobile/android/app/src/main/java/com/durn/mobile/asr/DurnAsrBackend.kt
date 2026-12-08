package com.durn.mobile.asr

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.AssetManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.SystemClock
import android.util.Log
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineRecognizer
import com.k2fsa.sherpa.onnx.OnlineRecognizerConfig
import com.k2fsa.sherpa.onnx.OnlineStream
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * 手机端本地语音识别后端（sherpa-onnx streaming zipformer zh int8）。
 *
 * 生命周期与桌面 `DurnASRBackend` 对齐：
 * start → 返回真实音频文件路径；stop → 返回 transcript + asrStatus；cancel → 丢弃。
 * 识别全程在本机推理，仅首次准备模型时需要网络。
 *
 * 所有回调在后台线程触发，调用方（IME / RN 桥接）负责切主线程。
 */
object DurnAsrBackend {
    private const val TAG = "DurnAsr"
    private const val SAMPLE_RATE = 16000
    private const val ENCODER = "encoder-epoch-99-avg-1.int8.onnx"
    private const val DECODER = "decoder-epoch-99-avg-1.int8.onnx"
    private const val JOINER = "joiner-epoch-99-avg-1.int8.onnx"
    private const val TOKENS = "tokens.txt"

    data class Result(
        val transcript: String,
        val asrStatus: String,
        val audioPath: String?,
        val durationMs: Long,
        val elapsedMs: Long,
    )

    data class Status(
        val modelReady: Boolean,
        val modelDetail: String,
        val modelProgress: Int,
        val recording: Boolean,
        val processing: Boolean,
        val detail: String,
    )

    private val executor = Executors.newSingleThreadExecutor()
    private val lock = Any()

    private var recognizer: OnlineRecognizer? = null
    private var stream: OnlineStream? = null
    private var audioRecord: AudioRecord? = null
    private var recordThread: Thread? = null
    private var audioOut: FileOutputStream? = null
    private var audioFile: File? = null

    @Volatile
    private var recording = false

    @Volatile
    private var processing = false

    @Volatile
    private var samplesWritten = 0L

    @Volatile
    private var partialText = ""

    @Volatile
    private var recordError: String? = null

    private var startedAt = 0L

    fun hasMicPermission(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    /**
     * 后台预热：模型就绪且启用时提前加载 recognizer，使首次点语音时麦克风能几乎
     * 即时启动，避免「正在听」提示出现前的模型加载阶段导致前几秒语音丢失。
     * 已加载 / 未就绪 / 已停用 时立即返回，可安全重复调用。
     */
    fun warmUp(context: Context) {
        executor.execute {
            if (synchronized(lock) { recognizer } != null) return@execute
            if (!AsrModelManager.isEnabled(context)) return@execute
            if (!AsrModelManager.isReady(context)) return@execute
            ensureRecognizer(context)
        }
    }

    fun status(context: Context): Status {
        val model = AsrModelManager.status(context)
        val detail = when {
            model.downloading -> "首次准备：${model.detail}"
            recording -> "正在听…"
            processing -> "正在识别…"
            model.ready && !model.enabled -> "识别模型已停用，请在模型管理中启用"
            model.ready -> "sherpa-onnx · 中文量化模型 · 本地推理"
            else -> "模型未下载"
        }
        return Status(
            modelReady = model.ready,
            modelDetail = model.detail,
            modelProgress = model.progress,
            recording = recording,
            processing = processing,
            detail = detail,
        )
    }

    /**
     * 开始录音并实时识别。
     * onState(state, message, progress)  state ∈ downloading/preparing/recording/error
     * onStarted(audioPath, error)
     */
    fun start(
        context: Context,
        noteId: String,
        onState: (String, String, Int) -> Unit,
        onPartial: (String) -> Unit,
        onStarted: (String?, String?) -> Unit,
    ) {
        executor.execute {
            if (recording) {
                onStarted(null, "已在录音中")
                return@execute
            }
            if (!hasMicPermission(context)) {
                onStarted(null, "缺少麦克风权限：请先在启椟 App 中授予麦克风权限")
                onState("error", "缺少麦克风权限", 0)
                return@execute
            }
            if (!AsrModelManager.isEnabled(context)) {
                val message = "识别模型已停用：请在「模型管理」中启用后再使用语音输入"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }
            if (!AsrModelManager.isReady(context)) {
                onState("downloading", "首次使用，正在下载中文识别模型…", 0)
                val (ok, message) = AsrModelManager.ensure(context) { percent, detail ->
                    onState("downloading", detail, percent)
                }
                if (!ok) {
                    onState("error", message, 0)
                    onStarted(null, message)
                    return@execute
                }
            }
            onState("preparing", "正在加载本地模型…", 100)
            val rec = ensureRecognizer(context)
            if (rec == null) {
                val message = "本地模型加载失败：文件可能缺失，请重新下载"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }

            val newStream = rec.createStream()
            val dir = File(context.filesDir, "recordings").apply { mkdirs() }
            val file = File(dir, "$noteId.wav")
            val out = try {
                FileOutputStream(file).also { WavUtil.writePlaceholderHeader(it) }
            } catch (e: Exception) {
                newStream.release()
                val message = "无法创建录音文件：${e.message}"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }

            val minBuffer = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            val bufferSize = maxOf(minBuffer, 6400 * 2 * 2)
            val audio = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufferSize,
                )
            } catch (e: Exception) {
                runCatching { out.close() }
                newStream.release()
                val message = "无法打开麦克风：${e.message}"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }
            if (audio.state != AudioRecord.STATE_INITIALIZED) {
                runCatching { audio.release() }
                runCatching { out.close() }
                newStream.release()
                val message = "麦克风初始化失败（可能被其他应用占用）"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }
            try {
                audio.startRecording()
            } catch (e: Exception) {
                runCatching { audio.release() }
                runCatching { out.close() }
                newStream.release()
                val message = "麦克风启动失败：${e.message}"
                onState("error", message, 0)
                onStarted(null, message)
                return@execute
            }

            synchronized(lock) {
                stream = newStream
                audioRecord = audio
                audioOut = out
                audioFile = file
                samplesWritten = 0
                partialText = ""
                recordError = null
                recording = true
                processing = false
            }
            startedAt = System.currentTimeMillis()

            val thread = Thread {
                val shortBuffer = ShortArray(3200)
                var lastPartialAt = 0L
                while (recording) {
                    val read = audio.read(shortBuffer, 0, shortBuffer.size)
                    if (read <= 0) {
                        if (read < 0) recordError = "麦克风读取失败：$read"
                        break
                    }
                    val floats = FloatArray(read) { shortBuffer[it] / 32768f }
                    try {
                        newStream.acceptWaveform(floats, SAMPLE_RATE)
                        while (rec.isReady(newStream)) rec.decode(newStream)
                    } catch (e: Exception) {
                        recordError = "识别失败：${e.message}"
                        break
                    }
                    val text = rec.getResult(newStream).text
                    val now = SystemClock.uptimeMillis()
                    if (text.isNotEmpty() && text != partialText && now - lastPartialAt > 200) {
                        partialText = text
                        lastPartialAt = now
                        runCatching { onPartial(text) }
                    }
                    val bytes = ByteArray(read * 2)
                    for (i in 0 until read) {
                        val v = shortBuffer[i].toInt()
                        bytes[i * 2] = (v and 0xff).toByte()
                        bytes[i * 2 + 1] = ((v shr 8) and 0xff).toByte()
                    }
                    try {
                        out.write(bytes)
                        synchronized(lock) { samplesWritten += read }
                    } catch (e: Exception) {
                        recordError = "录音写盘失败：${e.message}"
                        break
                    }
                }
            }.apply { name = "DurnAsrRecord" }
            synchronized(lock) { recordThread = thread }
            thread.start()
            onState("recording", "正在听… 再次点击麦克风结束", 100)
            onStarted(file.absolutePath, null)
        }
    }

    /** 停止录音并完成离线推理。回调在后台线程。 */
    fun stop(callback: (Result) -> Unit) {
        executor.execute {
            var audio: AudioRecord? = null
            var file: File? = null
            var newStream: OnlineStream? = null
            var rec: OnlineRecognizer? = null
            val idle = synchronized(lock) {
                if (!recording && stream == null) {
                    true
                } else {
                    recording = false
                    processing = true
                    audio = audioRecord
                    file = audioFile
                    newStream = stream
                    rec = recognizer
                    false
                }
            }
            if (idle) {
                callback(Result("", "idle", null, 0, 0))
                return@execute
            }
            runCatching { audio?.stop() }
            runCatching { audio?.release() }
            runCatching { recordThread?.join(1500) }
            val out = synchronized(lock) { audioOut }
            runCatching { out?.flush() }
            runCatching { out?.close() }
            file?.let { runCatching { WavUtil.patchHeader(it) } }

            val elapsedStart = SystemClock.uptimeMillis()
            var transcript = ""
            if (newStream != null && rec != null) {
                try {
                    newStream.inputFinished()
                    while (rec.isReady(newStream)) rec.decode(newStream)
                    transcript = rec.getResult(newStream).text.trim()
                } catch (e: Exception) {
                    Log.e(TAG, "final decode failed", e)
                    recordError = recordError ?: "识别失败：${e.message}"
                }
            }
            runCatching { newStream?.release() }

            val durationMs = (samplesWritten * 1000L / SAMPLE_RATE)
            val error = recordError
            synchronized(lock) {
                stream = null
                audioRecord = null
                audioOut = null
                audioFile = null
                recordThread = null
                processing = false
            }
            val asrStatus = when {
                error != null -> "onDeviceError"
                transcript.isEmpty() -> "noSpeech"
                else -> "onDevice"
            }
            val message = error ?: transcript
            val result = Result(
                transcript = if (error != null) "" else transcript,
                asrStatus = asrStatus,
                audioPath = file?.absolutePath,
                durationMs = durationMs,
                elapsedMs = elapsedStart.let { SystemClock.uptimeMillis() - it },
            )
            callback(result)
        }
    }

    /** 放弃本次输入：停止麦克风、删除音频、不产生转写。 */
    fun cancel(context: Context?) {
        executor.execute {
            synchronized(lock) { recording = false }
            val audio = synchronized(lock) { audioRecord }
            runCatching { audio?.stop() }
            runCatching { audio?.release() }
            runCatching { recordThread?.join(1200) }
            val out = synchronized(lock) { audioOut }
            runCatching { out?.close() }
            val newStream = synchronized(lock) { stream }
            runCatching { newStream?.release() }
            val file = synchronized(lock) { audioFile }
            if (file != null && file.exists()) runCatching { file.delete() }
            synchronized(lock) {
                stream = null
                audioRecord = null
                audioOut = null
                audioFile = null
                recordThread = null
                processing = false
                samplesWritten = 0
            }
        }
    }

    /**
     * 对已有 WAV 跑真实离线推理（诊断/自动化验证用；与录音路径共用同一模型与解码）。
     */
    fun transcribeWav(context: Context, path: String, callback: (Result) -> Unit) {
        executor.execute {
            val start = SystemClock.uptimeMillis()
            if (!AsrModelManager.isEnabled(context)) {
                callback(Result("", "modelDisabled", path, 0, SystemClock.uptimeMillis() - start))
                Log.e(TAG, "model disabled by user")
                return@execute
            }
            if (!AsrModelManager.isReady(context)) {
                val (ok, message) = AsrModelManager.ensure(context) { _, _ -> }
                if (!ok) {
                    callback(Result("", "modelUnavailable", path, 0, SystemClock.uptimeMillis() - start))
                    Log.e(TAG, "model unavailable: $message")
                    return@execute
                }
            }
            val rec = ensureRecognizer(context)
            if (rec == null) {
                callback(Result("", "modelUnavailable", path, 0, SystemClock.uptimeMillis() - start))
                return@execute
            }
            val samples = try {
                WavUtil.read(File(path))
            } catch (e: Exception) {
                Log.e(TAG, "read wav failed", e)
                callback(Result("", "audioError", path, 0, SystemClock.uptimeMillis() - start))
                return@execute
            }
            val newStream = rec.createStream()
            var text = ""
            try {
                newStream.acceptWaveform(samples.data, samples.sampleRate)
                newStream.inputFinished()
                while (rec.isReady(newStream)) rec.decode(newStream)
                text = rec.getResult(newStream).text.trim()
            } catch (e: Exception) {
                Log.e(TAG, "decode wav failed", e)
            } finally {
                runCatching { newStream.release() }
            }
            val durationMs = samples.data.size * 1000L / samples.sampleRate
            callback(
                Result(
                    transcript = text,
                    asrStatus = if (text.isEmpty()) "noSpeech" else "onDevice",
                    audioPath = path,
                    durationMs = durationMs,
                    elapsedMs = SystemClock.uptimeMillis() - start,
                ),
            )
        }
    }

    private fun ensureRecognizer(context: Context): OnlineRecognizer? {
        synchronized(lock) { recognizer?.let { return it } }
        val dir = AsrModelManager.modelDir(context)
        val config = OnlineRecognizerConfig().apply {
            featConfig = FeatureConfig(SAMPLE_RATE, 80)
            modelConfig = OnlineModelConfig().apply {
                transducer = OnlineTransducerModelConfig(
                    File(dir, ENCODER).absolutePath,
                    File(dir, DECODER).absolutePath,
                    File(dir, JOINER).absolutePath,
                )
                tokens = File(dir, TOKENS).absolutePath
                numThreads = 2
                modelType = "zipformer"
                debug = false
            }
            enableEndpoint = false
            decodingMethod = "greedy_search"
        }
        return try {
            // 模型来自应用私有目录的绝对路径；sherpa 在 assetManager 非空时
            // 读到绝对路径会直接 abort（file-utils.cc:ReadFile），必须传 null。
            val created = OnlineRecognizer(null as AssetManager?, config)
            synchronized(lock) { recognizer = created }
            Log.i(TAG, "recognizer ready: ${AsrModelManager.MODEL_ID}")
            created
        } catch (e: Throwable) {
            Log.e(TAG, "OnlineRecognizer init failed", e)
            null
        }
    }
}
