package com.durn.mobile.bridge

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import com.durn.mobile.air.AirTransfer
import com.durn.mobile.corpus.CorpusItem
import com.durn.mobile.identity.DeviceIdentityManager
import com.durn.mobile.sync.DurnSyncCoordinator
import com.durn.mobile.sync.DurnSyncHost
import com.durn.mobile.sync.DurnSyncListener
import com.durn.mobile.sync.PairedDevice
import com.durn.mobile.sync.SyncStatus
import com.durn.sync.SyncPeer
import com.durn.sync.SyncStopReason
import com.facebook.react.bridge.ActivityEventListener
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.modules.core.DeviceEventManagerModule

/**
 * RN ↔ 原生桥接。协议/加密/传输/配对全部在原生层（:durn-sync + :app sync 包），
 * JS 只通过以下方法与事件交互——保持 TR-2.3 的清晰边界。
 *
 * 事件：
 *  - onPeersChanged(peers: Array<{key,deviceID,name,displayName,endpoint,model,pairDigest}>)
 *  - onPairedChanged(devices: Array<{deviceID,name,model,pairDigest,trusted,lastSeen}>)
 *  - onPairResult({deviceID,name,success,message})
 */
class DurnSyncModule(reactContext: ReactApplicationContext) :
    ReactContextBaseJavaModule(reactContext), ActivityEventListener {

    companion object {
        private const val REQUEST_PICK_FILE = 4711
    }

    private var mediaPlayer: android.media.MediaPlayer? = null
    private var pickFilePromise: Promise? = null

    init {
        reactApplicationContext.addActivityEventListener(this)
    }

    override fun invalidate() {
        reactApplicationContext.removeActivityEventListener(this)
        super.invalidate()
    }

    override fun onActivityResult(
        activity: Activity,
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        if (requestCode != REQUEST_PICK_FILE) return
        val promise = pickFilePromise ?: return
        pickFilePromise = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            promise.resolve(null)
            return
        }
        // 多选走 clipData，单选走 data；统一成 uri 列表后逐个复制到缓存。
        val uris = ArrayList<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
        }
        if (uris.isEmpty()) data.data?.let { uris.add(it) }
        if (uris.isEmpty()) {
            promise.resolve(null)
            return
        }
        try {
            val arr = Arguments.createArray()
            for (uri in uris) {
                val name = queryName(uri)
                val out = java.io.File(AirTransfer.outgoingDir(reactApplicationContext), AirTransfer.sanitize(name))
                reactApplicationContext.contentResolver.openInputStream(uri)?.use { input ->
                    out.outputStream().use { output -> input.copyTo(output) }
                } ?: throw IllegalStateException("无法读取所选文件")
                arr.pushMap(Arguments.createMap().apply {
                    putString("name", out.name)
                    putDouble("size", out.length().toDouble())
                    putString("path", out.absolutePath)
                })
            }
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("AIR_PICK_ERROR", e)
        }
    }

    override fun onNewIntent(intent: Intent) {}

    private fun queryName(uri: Uri): String {
        reactApplicationContext.contentResolver
            .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c ->
                if (c.moveToFirst()) {
                    val index = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) return c.getString(index)
                }
            }
        return uri.lastPathSegment ?: "durn-transfer.bin"
    }

    private val coordinator by lazy {
        // 进程级共享实例：输入法服务可能已经先把它启动起来，这里只补界面监听，
        // 不能各建一份（会争同一 TCP 端口与 NSD 服务名）。
        DurnSyncHost.shared(reactApplicationContext).also { c ->
            c.setListener(
                object : DurnSyncListener {
                    override fun onPeersChanged(peers: List<SyncPeer>) = emitPeers(peers)
                    override fun onPairedChanged(devices: List<PairedDevice>) = emitPaired(devices)
                    override fun onPairResult(
                        deviceID: String,
                        name: String,
                        success: Boolean,
                        message: String,
                    ) = emitPairResult(deviceID, name, success, message)

                    override fun onSyncStatusChanged(status: SyncStatus) = emitSyncStatus(status)

                    override fun onSyncResult(success: Boolean, message: String) =
                        emitSyncResult(success, message)

                    override fun onRecorderChanged() = emit("onRecorderChanged", Arguments.createMap())

                    override fun onClipboardChanged() =
                        emit("onClipboardChanged", Arguments.createMap())

                    override fun onAirProgress(sent: Int, total: Int, name: String, finished: Boolean) =
                        emit("onAirProgress", Arguments.createMap().apply {
                            putInt("sent", sent)
                            putInt("total", total)
                            putString("name", name)
                            putBoolean("finished", finished)
                        })

                    override fun onAirChanged() = emit("onAirChanged", Arguments.createMap())

                    override fun onSyncLogChanged() =
                        emit("onSyncLogChanged", Arguments.createMap())
                },
            )
        }
    }

    override fun getName(): String = "DurnSync"

    @ReactMethod
    fun getDeviceIdentity(promise: Promise) {
        try {
            val id = DeviceIdentityManager.get(reactApplicationContext)
            val map = Arguments.createMap().apply {
                putString("deviceID", id.deviceID)
                putString("pairCode", id.pairCode)
                putString("pairDigest", id.pairDigest)
                putString("deviceName", id.deviceName)
                putString("hardwareModel", id.hardwareModel)
                putString("publicKey", id.publicKeyBase64)
            }
            promise.resolve(map)
        } catch (e: Exception) {
            promise.reject("IDENTITY_ERROR", e)
        }
    }

    /** 启动协调器：TCP 监听 + Bonjour 广播 + 发现对端。设备页挂载时调用。 */
    @ReactMethod
    fun start() {
        coordinator.start()
    }

    /**
     * 释放运行时资源（TCP 监听 / 广播 / 发现）。**不清除**「用户开启过同步」的持久化意图，
     * 进程重建后由常驻输入法服务自动恢复。页面卸载不要再调用它：协调器由进程托管。
     */
    @ReactMethod
    fun stop() {
        coordinator.stop(SyncStopReason.RuntimeReleased)
    }

    /** 兼容旧调用：startDiscovery ≡ start。 */
    @ReactMethod
    fun startDiscovery() = start()

    @ReactMethod
    fun stopDiscovery() = stop()

    @ReactMethod
    fun getPairedDevices(promise: Promise) {
        try {
            val arr = Arguments.createArray()
            for (d in coordinator.pairedDevices()) arr.pushMap(pairedToMap(d))
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("PAIRED_ERROR", e)
        }
    }

    /** 撤销配对：清除本机共享密钥并停止对该设备的同步；失败会回滚。 */
    @ReactMethod
    fun unpair(deviceID: String, promise: Promise) {
        try {
            coordinator.unpair(deviceID) { success, message ->
                if (success) promise.resolve(message) else promise.reject("UNPAIR_FAILED", message)
            }
        } catch (e: Exception) {
            promise.reject("UNPAIR_ERROR", e)
        }
    }

    /** 连接/授权/同步日志（原生侧已按 7 天 + 条数上限清理）。 */
    @ReactMethod
    fun getSyncLog(promise: Promise) {
        try {
            val arr = Arguments.createArray()
            for (e in coordinator.syncLog()) {
                arr.pushMap(Arguments.createMap().apply {
                    putString("id", e.id)
                    putDouble("timeMs", e.timeMs.toDouble())
                    putString("kind", e.kind.wire)
                    putString("deviceID", e.deviceID)
                    putString("deviceName", e.deviceName)
                    putString("result", e.result.wire)
                    putString("reason", e.reason)
                    putInt("recordCount", e.recordCount)
                    putDouble("durationMs", e.durationMs.toDouble())
                    putBoolean("incremental", e.incremental)
                })
            }
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("SYNC_LOG_ERROR", e)
        }
    }

    /** 向已发现的对端发起配对：code 为对端屏幕显示的串码。 */
    @ReactMethod
    fun pair(peerKey: String, code: String, promise: Promise) {
        try {
            coordinator.pair(peerKey, code) { success, message ->
                if (success) promise.resolve(message) else promise.reject("PAIR_FAILED", message)
            }
        } catch (e: Exception) {
            promise.reject("PAIR_ERROR", e)
        }
    }

    /** 配对后发一条正确签名的 ping（桌面记录“收到 ping”）。 */
    @ReactMethod
    fun sendPing(deviceID: String, promise: Promise) {
        promise.resolve(coordinator.sendPing(deviceID))
    }

    /** 诊断：发一条错误签名的帧，桌面应拒绝（TR-3.2 证据）。 */
    @ReactMethod
    fun sendBadAuthProbe(deviceID: String, promise: Promise) {
        promise.resolve(coordinator.sendBadAuthProbe(deviceID))
    }

    // MARK: - 语料同步（Task 4）

    /** 立即同步：向在线已配对桌面发送签名 snapshot。 */
    @ReactMethod
    fun syncNow(promise: Promise) {
        try {
            coordinator.syncNow { success, message ->
                if (success) promise.resolve(message) else promise.reject("SYNC_FAILED", message)
            }
        } catch (e: Exception) {
            promise.reject("SYNC_ERROR", e)
        }
    }

    @ReactMethod
    fun getSyncStatus(promise: Promise) {
        try {
            promise.resolve(statusToMap(coordinator.syncStatus()))
        } catch (e: Exception) {
            promise.reject("SYNC_STATUS_ERROR", e)
        }
    }

    /** 自动同步开关（默认关，持久化在本地语料库设置里）。 */
    @ReactMethod
    fun setAutoSync(enabled: Boolean) {
        coordinator.setAutoSync(enabled)
    }

    /** 接收前确认开关（对齐桌面 requireReceiveConfirmation，默认关）。 */
    @ReactMethod
    fun setReceiveConfirmation(enabled: Boolean) {
        coordinator.setReceiveConfirmation(enabled)
    }

    /** 确认合并（accept=true）或忽略远端 snapshot。 */
    @ReactMethod
    fun confirmPendingSync(accept: Boolean, promise: Promise) {
        try {
            coordinator.confirmPendingSync(accept) { success, message ->
                if (success) promise.resolve(message) else promise.reject("PENDING_ERROR", message)
            }
        } catch (e: Exception) {
            promise.reject("PENDING_ERROR", e)
        }
    }

    @ReactMethod
    fun listCorpus(scope: String?, limit: Int, promise: Promise) {
        try {
            val arr = Arguments.createArray()
            for (item in coordinator.corpusItems(scope, limit)) arr.pushMap(corpusItemToMap(item))
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("CORPUS_ERROR", e)
        }
    }

    /** 新建本地短语并落库（随后可立即 syncNow 推送到桌面）。 */
    @ReactMethod
    fun addPhrase(title: String, content: String, triggerCode: String?, promise: Promise) {
        try {
            val id = coordinator.addLocalPhrase(title, content, triggerCode)
            promise.resolve(id)
        } catch (e: Exception) {
            promise.reject("PHRASE_ADD_ERROR", e)
        }
    }

    @ReactMethod
    fun updatePhrase(
        id: String,
        title: String,
        content: String,
        triggerCode: String?,
        promise: Promise,
    ) {
        try {
            promise.resolve(coordinator.updateLocalPhrase(id, title, content, triggerCode))
        } catch (e: Exception) {
            promise.reject("PHRASE_UPDATE_ERROR", e)
        }
    }

    // MARK: - 录音笔记（Task 8）

    @ReactMethod
    fun listRecorderNotes(promise: Promise) {
        try {
            val arr = Arguments.createArray()
            for (n in coordinator.recorderNotes()) {
                val path = coordinator.recorderAudioPath(n.id)
                arr.pushMap(
                    Arguments.createMap().apply {
                        putString("id", n.id)
                        putString("title", n.title)
                        putDouble("createdAt", n.createdAt)
                        putDouble("duration", n.duration)
                        putString("audioFileName", n.audioFileName)
                        putString("transcript", n.transcript)
                        putString("asrStatus", n.asrStatus)
                        putString("sourceDeviceID", n.sourceDeviceID)
                        putBoolean("hasAudio", path != null)
                    },
                )
            }
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("RECORDER_LIST_ERROR", e)
        }
    }

    @ReactMethod
    fun saveRecorderNote(
        id: String,
        title: String,
        durationSeconds: Double,
        audioFileName: String,
        transcript: String,
        asrStatus: String,
        promise: Promise,
    ) {
        try {
            promise.resolve(
                coordinator.saveRecorderNote(
                    id, title, durationSeconds, audioFileName, transcript, asrStatus,
                ),
            )
        } catch (e: Exception) {
            promise.reject("RECORDER_SAVE_ERROR", e)
        }
    }

    @ReactMethod
    fun updateRecorderTranscript(id: String, transcript: String, promise: Promise) {
        try {
            promise.resolve(coordinator.updateRecorderTranscript(id, transcript))
        } catch (e: Exception) {
            promise.reject("RECORDER_UPDATE_ERROR", e)
        }
    }

    /** 播放本地音频（音频仅存本机，不跨端）；返回是否已开始播放。 */
    @ReactMethod
    fun playRecorderAudio(id: String, promise: Promise) {
        val path = coordinator.recorderAudioPath(id)
        if (path == null) {
            promise.resolve(false)
            return
        }
        try {
            stopPlayback()
            val player = android.media.MediaPlayer()
            player.setDataSource(path)
            player.setOnCompletionListener { stopPlayback() }
            player.prepare()
            player.start()
            mediaPlayer = player
            promise.resolve(true)
        } catch (e: Exception) {
            stopPlayback()
            promise.reject("RECORDER_PLAY_ERROR", e)
        }
    }

    @ReactMethod
    fun stopRecorderAudio() {
        stopPlayback()
    }

    private fun stopPlayback() {
        mediaPlayer?.let { p ->
            runCatching { if (p.isPlaying) p.stop() }
            runCatching { p.release() }
        }
        mediaPlayer = null
    }

    // MARK: - 剪贴板（Task 9）

    @ReactMethod
    fun getClipboardState(promise: Promise) {
        try {
            val s = coordinator.clipboardState()
            val entries = Arguments.createArray()
            for (e in s.entries) {
                entries.pushMap(Arguments.createMap().apply {
                    putString("id", e.id)
                    putString("text", e.text)
                    putString("source", e.source)
                    putDouble("updatedAt", e.updatedAt)
                })
            }
            promise.resolve(Arguments.createMap().apply {
                putBoolean("autoSync", s.autoSync)
                putArray("entries", entries)
                putString("pendingText", s.pendingText)
                putString("pendingPeer", s.pendingPeer)
            })
        } catch (e: Exception) {
            promise.reject("CLIPBOARD_STATE_ERROR", e)
        }
    }

    @ReactMethod
    fun setClipboardAutoSync(enabled: Boolean) {
        coordinator.setClipboardAutoSync(enabled)
    }

    @ReactMethod
    fun copyClipboard(text: String) {
        coordinator.copyToClipboard(text)
    }

    /**
     * 只把配对串码本身写入系统剪贴板：去掉空白、不加前后缀，也不进入剪贴板历史/自动同步，
     * 避免把本机身份串码当作普通剪贴板内容同步给其它设备。
     */
    @ReactMethod
    fun copyPairCode(code: String, promise: Promise) {
        try {
            val clean = code.filterNot { it.isWhitespace() }
            if (clean.isEmpty()) {
                promise.reject("CLIPBOARD_COPY_ERROR", "串码为空")
                return
            }
            val clipboard = reactApplicationContext
                .getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(ClipData.newPlainText("Durn 配对串码", clean))
            promise.resolve(clean)
        } catch (e: Exception) {
            promise.reject("CLIPBOARD_COPY_ERROR", e)
        }
    }

    @ReactMethod
    fun sendClipboard(text: String, deviceID: String?, promise: Promise) {
        try {
            promise.resolve(coordinator.sendClipboard(text, deviceID))
        } catch (e: Exception) {
            promise.reject("CLIPBOARD_SEND_ERROR", e)
        }
    }

    @ReactMethod
    fun deleteClipboardEntry(id: String, promise: Promise) {
        try {
            promise.resolve(coordinator.deleteClipboardEntry(id))
        } catch (e: Exception) {
            promise.reject("CLIPBOARD_DELETE_ERROR", e)
        }
    }

    @ReactMethod
    fun confirmPendingTransfer(accept: Boolean, promise: Promise) {
        try {
            coordinator.confirmPendingTransfer(accept) { _, message ->
                promise.resolve(message)
            }
        } catch (e: Exception) {
            promise.reject("CLIPBOARD_CONFIRM_ERROR", e)
        }
    }

    // MARK: - 隔空传送（Task 10）

    @ReactMethod
    fun listAirTargets(promise: Promise) {
        try {
            val arr = Arguments.createArray()
            for (t in coordinator.airTargets()) {
                arr.pushMap(Arguments.createMap().apply {
                    putString("deviceID", t.deviceID)
                    putString("name", t.name)
                    putString("model", t.model)
                    putString("channel", t.channel)
                    putString("peerKey", t.peerKey)
                })
            }
            promise.resolve(arr)
        } catch (e: Exception) {
            promise.reject("AIR_TARGETS_ERROR", e)
        }
    }

    @ReactMethod
    fun getAirState(promise: Promise) {
        try {
            val s = coordinator.airState()
            promise.resolve(Arguments.createMap().apply {
                putString("sendingName", s.sendingName)
                putInt("sentChunks", s.sentChunks)
                putInt("totalChunks", s.totalChunks)
                putString("pendingFileName", s.pendingFileName)
                putDouble("pendingFileSize", s.pendingFileSize.toDouble())
                putString("pendingFrom", s.pendingFrom)
            })
        } catch (e: Exception) {
            promise.reject("AIR_STATE_ERROR", e)
        }
    }

    @ReactMethod
    fun sendAirText(text: String, deviceID: String?, promise: Promise) {
        try {
            promise.resolve(coordinator.sendAirText(text, deviceID))
        } catch (e: Exception) {
            promise.reject("AIR_TEXT_ERROR", e)
        }
    }

    @ReactMethod
    fun sendAirFile(path: String, deviceID: String?, promise: Promise) {
        Thread {
            try {
                promise.resolve(coordinator.sendAirFile(path, deviceID))
            } catch (e: Exception) {
                promise.reject("AIR_FILE_ERROR", e)
            }
        }.start()
    }

    @ReactMethod
    fun confirmPendingFile(accept: Boolean, promise: Promise) {
        try {
            coordinator.confirmPendingFile(accept) { _, message -> promise.resolve(message) }
        } catch (e: Exception) {
            promise.reject("AIR_CONFIRM_ERROR", e)
        }
    }

    /** 系统文件选择器（支持多选）；选择成功后返回应用缓存副本数组（可直接发送）。 */
    @ReactMethod
    fun pickFile(promise: Promise) {
        val activity: Activity? = reactApplicationContext.currentActivity
        if (activity == null) {
            promise.reject("AIR_PICK_ERROR", "当前没有可用 Activity")
            return
        }
        pickFilePromise = promise
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        activity.startActivityForResult(intent, REQUEST_PICK_FILE)
    }

    // MARK: - 事件发射

    private fun emitPeers(peers: List<SyncPeer>) {
        val arr = Arguments.createArray()
        for (p in peers) {
            arr.pushMap(
                Arguments.createMap().apply {
                    putString("key", p.key)
                    putString("deviceID", p.deviceID)
                    putString("name", p.name)
                    putString("displayName", p.displayName)
                    putString("endpoint", p.endpoint)
                    putString("model", p.model)
                    putString("pairDigest", p.pairDigest)
                },
            )
        }
        emit("onPeersChanged", arr)
    }

    private fun emitPaired(devices: List<PairedDevice>) {
        val arr = Arguments.createArray()
        for (d in devices) arr.pushMap(pairedToMap(d))
        emit("onPairedChanged", arr)
    }

    private fun emitPairResult(deviceID: String, name: String, success: Boolean, message: String) {
        val map = Arguments.createMap().apply {
            putString("deviceID", deviceID)
            putString("name", name)
            putBoolean("success", success)
            putString("message", message)
        }
        emit("onPairResult", map)
    }

    private fun emitSyncStatus(status: SyncStatus) {
        emit("onSyncStatusChanged", statusToMap(status))
    }

    private fun emitSyncResult(success: Boolean, message: String) {
        emit("onSyncResult", Arguments.createMap().apply {
            putBoolean("success", success)
            putString("message", message)
        })
    }

    private fun statusToMap(s: SyncStatus) = Arguments.createMap().apply {
        putInt("onlinePairedCount", s.onlinePairedCount)
        putInt("totalRecords", s.totalRecords)
        val counts = Arguments.createMap()
        for ((scope, n) in s.counts) counts.putInt(scope, n)
        putMap("counts", counts)
        putDouble("lastSyncAt", s.lastSyncAt)
        putString("lastSyncMessage", s.lastSyncMessage)
        putInt("conflictCount", s.conflictCount)
        putBoolean("autoSync", s.autoSync)
        putBoolean("receiveConfirmation", s.receiveConfirmation)
        putString("pendingSyncPeer", s.pendingSyncPeer)
        putInt("pendingSyncCount", s.pendingSyncCount)
    }

    private fun corpusItemToMap(item: CorpusItem) = Arguments.createMap().apply {
        putString("id", item.id)
        putString("scope", item.scope)
        putString("title", item.title)
        putString("preview", item.preview)
        putString("triggerCode", item.triggerCode)
        putDouble("updatedAt", item.updatedAt)
        putString("deviceID", item.deviceID)
    }

    private fun pairedToMap(d: PairedDevice) = Arguments.createMap().apply {
        putString("deviceID", d.deviceID)
        putString("name", d.name)
        putString("model", d.model)
        putString("pairDigest", d.pairDigest)
        putBoolean("trusted", d.trusted)
        putDouble("lastSeen", d.lastSeen)
    }

    private fun emit(name: String, data: Any) {
        reactApplicationContext
            .getJSModule(DeviceEventManagerModule.RCTDeviceEventEmitter::class.java)
            .emit(name, data)
    }
}
