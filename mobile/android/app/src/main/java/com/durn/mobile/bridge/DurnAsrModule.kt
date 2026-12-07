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
                    emitState("ready", message, 100)
                    promise.resolve(message)
                } else {
                    emitState("error", message, 0)
                    promise.reject("MODEL_DOWNLOAD_FAILED", message)
                }
            }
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
