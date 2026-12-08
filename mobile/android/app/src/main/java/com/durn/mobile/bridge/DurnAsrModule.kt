package com.durn.mobile.bridge

import android.os.Handler
import android.os.Looper
import com.durn.mobile.asr.AsrModelManager
import com.durn.mobile.asr.DurnAsrBackend
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.modules.core.DeviceEventManagerModule
import java.util.concurrent.Executors

/**
 * RN ↔ 本地语音识别桥接。
 *
 * 事件：onAsrState({state,message,progress})、onAsrPartial({text})
 * 方法：getStatus / ensureModel / startRecording / stopRecording / cancelRecording /
 *       transcribeWav（诊断：对已有 WAV 跑同一模型）
 */
class DurnAsrModule(reactContext: ReactApplicationContext) :
    ReactContextBaseJavaModule(reactContext) {

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    override fun getName(): String = "DurnAsr"

    @ReactMethod
    fun getStatus(promise: Promise) {
        try {
            val status = DurnAsrBackend.status(reactApplicationContext)
            promise.resolve(Arguments.createMap().apply {
                putBoolean("modelReady", status.modelReady)
                putString("modelDetail", status.modelDetail)
                putInt("modelProgress", status.modelProgress)
                putBoolean("recording", status.recording)
                putBoolean("processing", status.processing)
                putString("detail", status.detail)
                putBoolean(
                    "permissionGranted",
                    DurnAsrBackend.hasMicPermission(reactApplicationContext),
                )
                putString("modelDir", AsrModelManager.modelDir(reactApplicationContext).absolutePath)
                putString("modelId", AsrModelManager.MODEL_ID)
                putBoolean("modelEnabled", AsrModelManager.isEnabled(reactApplicationContext))
                putDouble(
                    "modelDownloadedBytes",
                    AsrModelManager.downloadedBytes(reactApplicationContext).toDouble(),
                )
                putDouble("modelTotalBytes", AsrModelManager.totalBytes().toDouble())
            })
        } catch (e: Exception) {
            promise.reject("ASR_STATUS_ERROR", e)
        }
    }

    /** 手动触发模型下载（语音开始也会自动触发）。 */
    @ReactMethod
    fun ensureModel(promise: Promise) {
        worker.execute {
            val (ok, message) = AsrModelManager.ensure(reactApplicationContext) { percent, detail ->
                main.post { emitState("downloading", detail, percent) }
            }
            main.post {
                if (ok) {
                    // 模型下载完成后后台预热 recognizer，后续录音可即时启动。
                    DurnAsrBackend.warmUp(reactApplicationContext)
                    emitState("ready", message, 100)
                    promise.resolve(message)
                } else {
                    emitState("error", message, 0)
                    promise.reject("MODEL_DOWNLOAD_FAILED", message)
                }
            }
        }
    }

    /** 启用 / 停用识别模型（不删除文件；停用后语音输入与录音转写被拒绝）。 */
    @ReactMethod
    fun setModelEnabled(enabled: Boolean, promise: Promise) {
        try {
            AsrModelManager.setEnabled(reactApplicationContext, enabled)
            // 启用后若模型就绪，后台预热 recognizer。
            if (enabled) DurnAsrBackend.warmUp(reactApplicationContext)
            promise.resolve(if (enabled) "模型已启用" else "模型已停用")
        } catch (e: Exception) {
            promise.reject("MODEL_ENABLE_ERROR", e)
        }
    }

    /** 删除模型文件，释放存储；之后可重新下载。 */
    @ReactMethod
    fun deleteModel(promise: Promise) {
        try {
            if (DurnAsrBackend.status(reactApplicationContext).recording) {
                promise.reject("MODEL_DELETE_ERROR", "正在录音，请先停止后再删除模型")
                return
            }
            val ok = AsrModelManager.deleteModel(reactApplicationContext)
            if (ok) promise.resolve("模型文件已删除")
            else promise.reject("MODEL_DELETE_ERROR", "模型正在下载，请稍后再试")
        } catch (e: Exception) {
            promise.reject("MODEL_DELETE_ERROR", e)
        }
    }

    @ReactMethod
    fun startRecording(noteId: String, promise: Promise) {
        DurnAsrBackend.start(
            context = reactApplicationContext,
            noteId = noteId,
            onState = { state, message, progress ->
                main.post { emitState(state, message, progress) }
            },
            onPartial = { text -> main.post { emitPartial(text) } },
            onStarted = { path, error ->
                main.post {
                    if (error != null || path == null) {
                        promise.reject("ASR_START_FAILED", error ?: "无法开始录音")
                    } else {
                        promise.resolve(path)
                    }
                }
            },
        )
    }

    @ReactMethod
    fun stopRecording(promise: Promise) {
        DurnAsrBackend.stop { result ->
            main.post {
                promise.resolve(Arguments.createMap().apply {
                    putString("transcript", result.transcript)
                    putString("asrStatus", result.asrStatus)
                    putString("audioPath", result.audioPath)
                    putDouble("durationMs", result.durationMs.toDouble())
                    putDouble("elapsedMs", result.elapsedMs.toDouble())
                })
            }
        }
    }

    @ReactMethod
    fun cancelRecording() {
        DurnAsrBackend.cancel(reactApplicationContext)
    }

    /** 诊断：对真机上的 WAV 文件跑真实离线推理（飞行模式下同样可用）。 */
    @ReactMethod
    fun transcribeWav(path: String, promise: Promise) {
        DurnAsrBackend.transcribeWav(reactApplicationContext, path) { result ->
            main.post {
                promise.resolve(Arguments.createMap().apply {
                    putString("transcript", result.transcript)
                    putString("asrStatus", result.asrStatus)
                    putDouble("durationMs", result.durationMs.toDouble())
                    putDouble("elapsedMs", result.elapsedMs.toDouble())
                })
            }
        }
    }

    private fun emitState(state: String, message: String, progress: Int) {
        emit(
            "onAsrState",
            Arguments.createMap().apply {
                putString("state", state)
                putString("message", message)
                putInt("progress", progress)
            },
        )
    }

    private fun emitPartial(text: String) {
        emit("onAsrPartial", Arguments.createMap().apply { putString("text", text) })
    }

    private fun emit(event: String, payload: Any) {
        reactApplicationContext
            .getJSModule(DeviceEventManagerModule.RCTDeviceEventEmitter::class.java)
            .emit(event, payload)
    }
}
