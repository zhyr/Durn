package com.durn.mobile.sync

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import com.durn.mobile.air.AirTransfer
import com.durn.mobile.clipboard.ClipboardEntry
import com.durn.mobile.clipboard.ClipboardStore
import com.durn.mobile.corpus.CorpusItem
import com.durn.mobile.corpus.CorpusStore
import com.durn.mobile.identity.DeviceIdentity
import com.durn.mobile.identity.DeviceIdentityManager
import com.durn.mobile.recorder.RecorderNote
import com.durn.mobile.recorder.RecorderStore
import com.durn.sync.AutoSyncGate
import com.durn.sync.DeviceCode
import com.durn.sync.IncomingEnvelopeListener
import com.durn.sync.NsdAdvertiser
import com.durn.sync.NsdDiscovery
import com.durn.sync.PairSecurity
import com.durn.sync.PeerDiscoveryListener
import com.durn.sync.SyncChannels
import com.durn.sync.SyncDeltaPlan
import com.durn.sync.SyncDeltaPlanner
import com.durn.sync.SyncEnvelope
import com.durn.sync.SyncKinds
import com.durn.sync.SyncLogEntry
import com.durn.sync.SyncLogKind
import com.durn.sync.SyncLogResult
import com.durn.sync.SyncLogSummary
import com.durn.sync.SyncPeer
import com.durn.sync.SyncRecord
import com.durn.sync.SyncScopes
import com.durn.sync.SyncStopReason
import com.durn.sync.TcpSyncClient
import com.durn.sync.TcpSyncServer
import java.util.UUID

/**
 * 手机端同步协调器，镜像桌面端 `LocalSyncCoordinator` 的配对生命周期：
 *  - start：起 TCP 监听 → 取端口 → 广播 Bonjour → 发现对端。
 *  - pair(peerKey, code)：构造 pairRequest（note=串码摘要、senderPublicKey=手机公钥），
 *    按桌面相同策略重发（3s 未应答 / 发送失败 1s 快重试，最多 3 次）。
 *  - 收到 pairAccept：仅接受本机请求过的 deviceID，派生共享密钥（HKDF，deviceID 字典序），
 *    持久化为已配对设备；后续帧用该密钥 HMAC 签名（桌面 isTrusted 校验）。
 *
 * 所有状态变更与回调封送到主线程；协议/加密/传输仍在原生层，JS 只通过桥接触发。
 */
/** 同步页展示所需的状态快照（在线设备 / 记录数 / 最近同步 / 冲突 / 自动同步）。 */
data class SyncStatus(
    val onlinePairedCount: Int,
    val totalRecords: Int,
    val counts: Map<String, Int>,
    val lastSyncAt: Double,
    val lastSyncMessage: String,
    val conflictCount: Int,
    val autoSync: Boolean,
    val receiveConfirmation: Boolean,
    val pendingSyncPeer: String,
    val pendingSyncCount: Int,
)

/** 开启「接收前确认」时暂存的远端快照，用户确认后才合并。 */
private data class PendingSync(
    val deviceID: String,
    val deviceName: String,
    val device: PairedDevice,
    val records: List<com.durn.sync.SyncRecord>,
)

/** 剪贴板状态快照（历史 + 自动同步 + 待确认传送）。 */
data class ClipboardState(
    val autoSync: Boolean,
    val entries: List<ClipboardEntry>,
    val pendingText: String,
    val pendingPeer: String,
)

/** 隔空传送的在线目标。 */
data class AirTarget(
    val deviceID: String,
    val name: String,
    val model: String?,
    val channel: String,
    val peerKey: String,
)

/** 隔空传送状态：当前发送进度 + 待确认保存的文件。 */
data class AirState(
    val sendingName: String,
    val sentChunks: Int,
    val totalChunks: Int,
    val pendingFileName: String,
    val pendingFileSize: Long,
    val pendingFrom: String,
)

interface DurnSyncListener {
    fun onPeersChanged(peers: List<SyncPeer>)
    fun onPairedChanged(devices: List<PairedDevice>)
    fun onPairResult(deviceID: String, name: String, success: Boolean, message: String)
    fun onSyncStatusChanged(status: SyncStatus)
    fun onSyncResult(success: Boolean, message: String)
    /** 远端录音笔记落地后通知 UI 刷新（默认空实现，避免旧调用方改动）。 */
    fun onRecorderChanged() {}
    /** 剪贴板历史或待确认传送变化（默认空实现）。 */
    fun onClipboardChanged() {}
    /** 隔空传送进度 / 待确认文件变化（默认空实现）。 */
    fun onAirProgress(sent: Int, total: Int, name: String, finished: Boolean) {}
    fun onAirChanged() {}
    /** 连接/授权/同步日志有新记录，UI 可刷新日志区。 */
    fun onSyncLogChanged() {}
}

class DurnSyncCoordinator(private val context: Context) {

    private val main = Handler(Looper.getMainLooper())

    private val identity: DeviceIdentity by lazy { DeviceIdentityManager.get(context) }

    private var discovery: NsdDiscovery? = null
    private var advertiser: NsdAdvertiser? = null
    private var server: TcpSyncServer? = null
    private var listener: DurnSyncListener? = null

    private var peersSnapshot: List<SyncPeer> = emptyList()

    /** 上一次记录的在线已配对设备，用于只在上下线时写连接日志。 */
    private val lastOnlinePairedIDs = LinkedHashSet<String>()

    /**
     * 自动同步去重：同一条连接（deviceID + endpoint）只自动发一次 snapshot，
     * 接收端最多弹一次确认；掉线/换端点重连后才再发。
     */
    private val autoSyncGate = AutoSyncGate()

    // 以下状态仅在主线程访问
    private val expectedPairAccepts = HashSet<String>()
    private val pairCallbacks = HashMap<String, (Boolean, String) -> Unit>()
    private var pairGeneration = 0
    private var pendingRetry: Runnable? = null
    private var autoSyncRunnable: Runnable? = null
    private var coalescedSyncRunnable: Runnable? = null
    private var pendingSync: PendingSync? = null
    private var pendingTransfer: PendingTransfer? = null
    private var clipboardManager: ClipboardManager? = null
    private var clipboardListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    /** 远端写入剪贴板时记录文本，监听器据此跳过回环。 */
    private var lastAppliedClipboard: String? = null

    // 剪贴板待投递队列：复制与送达解耦，离线也先入队，重连后补发。
    // 以下状态仅在主线程访问。
    private var pendingClips: MutableList<PendingClip> = mutableListOf()
    private var clipRetryRunnable: Runnable? = null
    @Volatile private var clipboardDeliveredCount = 0
    @Volatile private var clipboardFailedCount = 0
    @Volatile private var lastClipboardError: String = ""

    // 隔空传送：发送进度 + 分块重组缓冲 + 待确认文件
    @Volatile private var airSendingName: String = ""
    @Volatile private var airSentChunks: Int = 0
    @Volatile private var airTotalChunks: Int = 0
    private data class InboundFile(
        val name: String,
        val size: Long,
        val count: Int,
        val chunks: MutableMap<Int, ByteArray>,
        val deviceID: String,
        val deviceName: String,
        val channel: String,
        val firstSeen: Double,
    )
    private data class PendingFile(
        val name: String,
        val size: Long,
        val file: java.io.File,
        val deviceID: String,
        val deviceName: String,
        val channel: String,
    )
    private val inboundFiles = mutableMapOf<String, InboundFile>()
    private var pendingFile: PendingFile? = null

    private data class PendingTransfer(
        val deviceID: String,
        val deviceName: String,
        val device: PairedDevice,
        val text: String,
        val channel: String,
    )

    fun setListener(l: DurnSyncListener?) {
        listener = l
        l?.onPeersChanged(peersSnapshot)
        l?.onPairedChanged(PairedDeviceStore.all(context))
        l?.onSyncStatusChanged(syncStatus())
    }

    fun start() {
        main.post {
            // 记住用户的选择：进程重建后由输入法服务据此自动恢复同步。
            SyncEnabledStore.setEnabled(context, true)
            if (server != null) return@post
            // 启动时真正清理超过 7 天 / 超量的日志，而不是只在 UI 隐藏。
            SyncEventLogStore.pruneNow(context)
            val id = identity
            val srv = TcpSyncServer()
            val port = srv.start(
                object : IncomingEnvelopeListener {
                    override fun onEnvelope(envelope: SyncEnvelope, remoteHost: String) {
                        main.post { handleIncoming(envelope) }
                    }
                },
            )
            server = srv
            advertiser = NsdAdvertiser(context).also {
                it.start(port, id.deviceID, id.deviceName, id.hardwareModel, id.pairDigest)
            }
            discovery = NsdDiscovery(context, id.deviceID).also { d ->
                d.start(
                    object : PeerDiscoveryListener {
                        override fun onPeersChanged(peers: List<SyncPeer>) {
                            main.post {
                                peersSnapshot = peers
                                listener?.onPeersChanged(peers)
                                emitSyncStatus()
                                updateOnlineLog()
                                // 新在线/重连设备各自动同步一次；同一连接后续轮询直接跳过，
                                // 避免接收端（如 Mac 的「接收前确认」）每分钟重复弹窗。
                                autoSyncNewConnections()
                                // 对端重新上线：立即补发断网期间积压的剪贴板内容。
                                flushPendingClips()
                            }
                        }
                    },
                )
            }
            scheduleAutoSync()
            startClipboardMonitor()
            // 上次进程退出前没送达的剪贴板内容：继续尝试补发。
            pendingClips = ClipboardOutboxStore.load(context)
            scheduleClipboardRetry()
            flushPendingClips()
            emitSyncStatus()
        }
    }

    /**
     * 停止同步。
     *
     * 默认按「运行时释放」处理：只拆掉 TCP 监听 / Bonjour 广播 / 发现 / 剪贴板监听，
     * **不改** 用户开启过同步的持久化意图。之前这里无条件 setEnabled(false)，
     * 页面 unmount 就把意图清掉，常驻输入法服务再也不会恢复广播（桌面端永远发现不到手机）。
     * 只有用户主动关闭才用 [SyncStopReason.UserDisabled]。
     */
    fun stop(reason: SyncStopReason = SyncStopReason.RuntimeReleased) {
        main.post {
            cancelPendingRetry()
            cancelAutoSync()
            stopClipboardRetryLoop()
            pendingClips.clear()
            coalescedSyncRunnable?.let { main.removeCallbacks(it) }
            coalescedSyncRunnable?.let { main.removeCallbacks(it) }
            coalescedSyncRunnable = null
            stopClipboardMonitor()
            pairCallbacks.clear()
            expectedPairAccepts.clear()
            discovery?.stop()
            discovery = null
            advertiser?.stop()
            advertiser = null
            server?.stop()
            server = null
            autoSyncGate.reset()
            lastOnlinePairedIDs.clear()
            if (reason.clearsPersistedIntent) {
                SyncEnabledStore.setEnabled(context, false)
            }
        }
    }

    fun pairedDevices(): List<PairedDevice> = PairedDeviceStore.all(context)

    /** 连接/授权/同步日志（读取时已按 7 天 + 条数上限清理）。 */
    fun syncLog(): List<SyncLogEntry> = SyncEventLogStore.all(context)

    /**
     * 撤销配对：删除本机保存的共享密钥与配对状态，并停掉所有针对该设备的同步。
     * 写入失败会回滚并保留原配对，避免留下半配对状态。
     * 撤销后对端旧的签名帧会因找不到密钥而被拒绝，必须重新走配对流程。
     */
    fun unpair(deviceID: String, cb: ((Boolean, String) -> Unit)? = null) {
        main.post {
            val device = PairedDeviceStore.all(context).firstOrNull { it.deviceID == deviceID }
            if (device == null) {
                cb?.invoke(false, "该设备未配对")
                return@post
            }
            // 清理与该设备相关的临时状态，避免撤销后仍弹确认或继续接收。
            if (pendingSync?.deviceID == deviceID) pendingSync = null
            if (pendingTransfer?.deviceID == deviceID) pendingTransfer = null
            if (pendingFile?.deviceID == deviceID) {
                runCatching { pendingFile?.file?.delete() }
                pendingFile = null
                listener?.onAirChanged()
            }
            synchronized(inboundFiles) {
                inboundFiles.entries.removeAll { it.value.deviceID == deviceID }
            }
            expectedPairAccepts.remove(deviceID)
            pairCallbacks.remove(deviceID)
            // 重新配对后允许再次自动同步一次。
            autoSyncGate.forget(deviceID)

            if (!PairedDeviceStore.removeWithRollback(context, deviceID)) {
                // 存储失败：回滚保证原配对仍可用，明确告知用户。
                PairedDeviceStore.upsert(context, device)
                listener?.onPairedChanged(PairedDeviceStore.all(context))
                logEvent(
                    SyncLogKind.AUTH,
                    deviceID,
                    device.name,
                    SyncLogResult.FAILURE,
                    "撤销配对失败，已回滚",
                )
                emitSyncStatus()
                cb?.invoke(false, "撤销配对失败，已恢复原配对状态")
                return@post
            }
            listener?.onPairedChanged(PairedDeviceStore.all(context))
            // 撤销成功后丢弃增量游标：重新配对必须从头全量，不能凭旧游标漏传。
            SyncCursorStore.clear(context, deviceID)
            logEvent(
                SyncLogKind.AUTH,
                deviceID,
                device.name,
                SyncLogResult.SUCCESS,
                "已撤销配对并清除本机凭证",
            )
            // 若设备此前在线，再补一条连接断开记录。
            updateOnlineLog(mapOf(deviceID to device.name))
            emitSyncStatus()
            cb?.invoke(true, "已撤销与 ${device.name} 的配对，重新连接需再次配对")
        }
    }

    // MARK: - 日志

    private fun logEvent(
        kind: SyncLogKind,
        deviceID: String,
        deviceName: String,
        result: SyncLogResult,
        reason: String,
        recordCount: Int = 0,
        durationMs: Long = 0L,
        incremental: Boolean = false,
    ) {
        SyncEventLogStore.record(
            context, kind, deviceID, deviceName, result, reason,
            recordCount, durationMs, incremental,
        )
        listener?.onSyncLogChanged()
    }

    private fun pairedName(deviceID: String, fallback: String = ""): String =
        PairedDeviceStore.all(context).firstOrNull { it.deviceID == deviceID }?.name
            ?: fallback.ifBlank { deviceID.take(8) }

    /**
     * 只在「已配对设备上线/下线」时记录连接日志，避免发现回调重复造成刷屏。
     * 只读本地已配对列表，不触碰输入内容。
     */
    private fun updateOnlineLog(removedNames: Map<String, String> = emptyMap()) {
        val online = onlinePairedPeers()
        val nowIDs = online.keys
        for (id in nowIDs - lastOnlinePairedIDs) {
            logEvent(
                SyncLogKind.CONNECT,
                id,
                pairedName(id),
                SyncLogResult.SUCCESS,
                "已建立局域网连接",
            )
        }
        for (id in lastOnlinePairedIDs - nowIDs) {
            logEvent(
                SyncLogKind.CONNECT,
                id,
                removedNames[id] ?: pairedName(id),
                SyncLogResult.FAILURE,
                "连接已断开",
            )
        }
        lastOnlinePairedIDs.clear()
        lastOnlinePairedIDs.addAll(nowIDs)
    }

    // MARK: - 语料同步（Task 4）

    /** 当前在线（已发现且已配对）的局域网设备，按 deviceID 去重。 */
    private fun onlinePairedPeers(): Map<String, SyncPeer> {
        val pairedIDs = PairedDeviceStore.all(context)
            .filter { it.trusted && it.securityKey.isNotEmpty() }
            .map { it.deviceID }
            .toSet()
        val result = LinkedHashMap<String, SyncPeer>()
        for (peer in peersSnapshot) {
            if (peer.channel == SyncChannels.LAN && pairedIDs.contains(peer.deviceID)) {
                result[peer.deviceID] = peer
            }
        }
        return result
    }

    /**
     * 立即同步：按记录级增量给在线已配对设备发送变更（首次发送全量）。
     * 已配对即互相信任，接收端静默合并，不再逐次确认。
     */
    fun syncNow(cb: ((Boolean, String) -> Unit)? = null) {
        main.post {
            val targets = onlinePairedPeers()
            if (targets.isEmpty()) {
                val msg = "没有在线的已配对设备，本地数据未受影响"
                listener?.onSyncResult(false, msg)
                emitSyncStatus()
                cb?.invoke(false, msg)
                return@post
            }
            var devices = 0
            var totalRecords = 0
            var incremental = true
            for ((deviceID, peer) in targets) {
                val outcome = sendIncrementalTo(deviceID, peer, auto = false) ?: continue
                if (outcome.dispatched) {
                    devices += 1
                    totalRecords += outcome.recordCount
                    if (!outcome.incremental) incremental = false
                }
            }
            val msg = if (devices == 0) {
                "没有变更，未发送（增量 0 条）"
            } else {
                "已向 $devices 台设备发送 $totalRecords 条${if (incremental) "增量" else "全量"}记录"
            }
            CorpusStore.markSyncAttempt(context, msg)
            listener?.onSyncResult(true, msg)
            emitSyncStatus()
            cb?.invoke(true, msg)
        }
    }

    /**
     * 自动同步：只给「本次新出现 / 重连后端点变化」的在线已配对设备各发一次，
     * 首次为全量、之后为增量；同一连接内绝不重复推送未变化的数据。
     */
    private fun autoSyncNewConnections() {
        if (!CorpusStore.autoSync(context) || server == null) return
        val online = onlinePairedPeers()
        val endpoints = online.mapValues { (_, peer) -> peer.endpoint }
        val pendingIDs = autoSyncGate.begin(endpoints)
        if (pendingIDs.isEmpty()) return
        for (deviceID in pendingIDs) {
            val peer = online[deviceID] ?: continue
            // 只有真正交付才把这条连接标记为「已自动同步」；失败保留，60 秒轮询会重试。
            // 旧实现只要派发成功就标记，同一条连接上的失败再也不会重发。
            sendIncrementalTo(deviceID, peer, auto = true) { delivered ->
                autoSyncGate.finish(deviceID, peer.endpoint, delivered)
            }
        }
        emitSyncStatus()
    }

    /**
     * 已连接设备的变化推送：只发送指纹变化的记录。
     * 没有变化时不会发出任何帧，避免每分钟重复推同一批数据。
     */
    private fun autoSyncConnectedChanges() {
        if (!CorpusStore.autoSync(context) || server == null) return
        for ((deviceID, peer) in onlinePairedPeers()) {
            // 游标为空时这里会补发全量（例如首次发送失败后自动重试）；
            // 游标已存在时只推送指纹变化的记录。
            sendIncrementalTo(deviceID, peer, auto = true)
        }
    }

    /** 本地词条/短语变更后的短窗口合并：1.5 秒内的多次修改只推一次增量。 */
    private fun scheduleCoalescedSync() {
        if (!CorpusStore.autoSync(context) || server == null) return
        coalescedSyncRunnable?.let { main.removeCallbacks(it) }
        val runnable = Runnable {
            coalescedSyncRunnable = null
            autoSyncConnectedChanges()
        }
        coalescedSyncRunnable = runnable
        main.postDelayed(runnable, COALESCE_WINDOW_MS)
    }

    private data class SendOutcome(
        val recordCount: Int,
        val incremental: Boolean,
        val dispatched: Boolean,
    )

    /**
     * 计算并发送一台设备的增量。游标为空时发送全量；否则只发送新增/变更/删除（墓碑）。
     * 按 [SyncDeltaPlanner.MAX_RECORDS_PER_PAGE] 分页，避免单帧过大。
     */
    private fun sendIncrementalTo(
        deviceID: String,
        peer: SyncPeer,
        auto: Boolean,
        onComplete: ((Boolean) -> Unit)? = null,
    ): SendOutcome? {
        val paired = PairedDeviceStore.all(context).firstOrNull { it.deviceID == deviceID }
        if (paired == null || paired.securityKey.isEmpty()) {
            onComplete?.invoke(false)
            return null
        }
        val id = identity
        val localRecords = (
            CorpusStore.exportAll(context, CorpusStore.defaultScopes) +
                RecorderStore.exportRecords(context, id.deviceID)
            ).distinctBy { it.id }
            // 对端自己产生的记录不需要回传，避免同步回声与无意义的重复流量。
            .filter { it.deviceID != deviceID }
        val cursor = SyncCursorStore.load(context, deviceID)
        val plan: SyncDeltaPlan = SyncDeltaPlanner.plan(localRecords, cursor)
        if (plan.isEmpty) {
            if (!auto) {
                logEvent(
                    SyncLogKind.SYNC,
                    deviceID,
                    paired.name,
                    SyncLogResult.SUCCESS,
                    "无变更，未发送",
                    recordCount = 0,
                    incremental = true,
                )
            }
            onComplete?.invoke(true)
            return SendOutcome(recordCount = 0, incremental = true, dispatched = false)
        }
        val scopes = (CorpusStore.defaultScopes + SyncScopes.RECORDER).sorted()
        val startedAt = System.currentTimeMillis()
        var remaining = plan.pages.size
        var failed = false
        for ((index, page) in plan.pages.withIndex()) {
            val env = SyncEnvelope(
                messageID = UUID.randomUUID().toString(),
                kind = if (plan.full) SyncKinds.SNAPSHOT else SyncKinds.DELTA,
                deviceID = id.deviceID,
                deviceName = id.deviceName,
                deviceModel = id.hardwareModel.ifEmpty { null },
                pairDigest = id.pairDigest,
                channel = SyncChannels.LAN,
                scopes = scopes,
                records = page,
                timestamp = nowSeconds(),
                checksum = 0uL,
            ).withComputedChecksum().let { PairSecurity.authenticate(it, paired.securityKey) }
            android.util.Log.i(
                "DurnSync",
                "${if (auto) "auto " else ""}send ${if (plan.full) "snapshot" else "delta"} " +
                    "page ${index + 1}/${plan.pages.size} -> ${peer.endpoint} records=${page.size}",
            )
            TcpSyncClient.send(env, peer.endpoint) { delivered ->
                android.util.Log.i(
                    "DurnSync",
                    "page ${index + 1}/${plan.pages.size} delivered=$delivered -> ${peer.endpoint}",
                )
                main.post {
                    if (delivered) {
                        // 只有真正交付的页才推进游标，失败页下次会重发。
                        val current = SyncCursorStore.load(context, deviceID)
                        SyncDeltaPlanner.advance(current, page)
                        SyncCursorStore.save(context, deviceID, current)
                    } else {
                        failed = true
                    }
                    remaining -= 1
                    if (remaining == 0) {
                        val elapsed = System.currentTimeMillis() - startedAt
                        val pageSuffix = if (plan.pages.size > 1) "，${plan.pages.size} 页" else ""
                        logEvent(
                            SyncLogKind.SYNC,
                            deviceID,
                            paired.name,
                            if (failed) SyncLogResult.FAILURE else SyncLogResult.SUCCESS,
                            SyncLogSummary.sync(
                                plan.records.size, elapsed, !plan.full, auto,
                            ) + pageSuffix,
                            recordCount = plan.records.size,
                            durationMs = elapsed,
                            incremental = !plan.full,
                        )
                        if (!auto) {
                            listener?.onSyncResult(
                                !failed,
                                if (failed) "同步发送失败，稍后会自动重试" else "同步完成",
                            )
                        }
                        onComplete?.invoke(!failed)
                        emitSyncStatus()
                    }
                }
            }
        }
        return SendOutcome(
            recordCount = plan.records.size,
            incremental = !plan.full,
            dispatched = true,
        )
    }

    /** 同步页状态快照。 */
    fun syncStatus(): SyncStatus {
        val s = CorpusStore.summary(context)
        return SyncStatus(
            onlinePairedCount = onlinePairedPeers().size,
            totalRecords = s.total,
            counts = s.counts,
            lastSyncAt = s.lastSyncAt,
            lastSyncMessage = s.lastSyncMessage,
            conflictCount = s.conflictCount,
            autoSync = s.autoSync,
            receiveConfirmation = CorpusStore.receiveConfirmation(context),
            pendingSyncPeer = pendingSync?.deviceName ?: "",
            pendingSyncCount = pendingSync?.records?.size ?: 0,
        )
    }

    /** 自动同步开关（默认开）。已配对设备连接后静默交换增量，用户可整体关闭。 */
    fun setAutoSync(enabled: Boolean) {
        main.post {
            CorpusStore.setAutoSync(context, enabled)
            if (enabled) {
                autoSyncGate.reset()
                autoSyncNewConnections()
                autoSyncConnectedChanges()
            }
            scheduleAutoSync()
            emitSyncStatus()
        }
    }

    /** 接收文件前确认（默认关）。普通语料同步与剪贴板历史始终静默，不受此开关影响。 */
    fun setReceiveConfirmation(enabled: Boolean) {
        main.post {
            CorpusStore.setReceiveConfirmation(context, enabled)
            emitSyncStatus()
        }
    }

    /**
     * 处理「接收前确认」的待办：accept=true 合并并回 ACK，false 丢弃且不改本地。
     */
    fun confirmPendingSync(accept: Boolean, cb: ((Boolean, String) -> Unit)? = null) {
        main.post {
            val pending = pendingSync
            if (pending == null) {
                cb?.invoke(false, "没有待确认的同步数据")
                return@post
            }
            pendingSync = null
            if (!accept) {
                val msg = "已忽略 ${pending.deviceName} 的 ${pending.records.size} 条记录，本地未改动"
                listener?.onSyncResult(true, msg)
                emitSyncStatus()
                cb?.invoke(true, msg)
                return@post
            }
            val result = applyIncoming(pending.records)
            PairedDeviceStore.upsert(context, pending.device.copy(lastSeen = nowSeconds()))
            sendSyncAck(pending.deviceName, pending.deviceID, pending.device, pending.records.size)
            listener?.onPairedChanged(PairedDeviceStore.all(context))
            listener?.onSyncResult(true, result)
            emitSyncStatus()
            cb?.invoke(true, result)
        }
    }

    fun corpusItems(scope: String?, limit: Int): List<CorpusItem> =
        CorpusStore.items(context, scope, limit)

    fun addLocalPhrase(title: String, content: String, triggerCode: String?): String {
        val id = CorpusStore.addPhrase(context, identity.deviceID, title, content, triggerCode)
        main.post {
            emitSyncStatus()
            scheduleCoalescedSync()
        }
        return id
    }

    fun updateLocalPhrase(
        id: String,
        title: String,
        content: String,
        triggerCode: String?,
    ): Boolean {
        val ok = CorpusStore.updatePhrase(context, identity.deviceID, id, title, content, triggerCode)
        main.post {
            emitSyncStatus()
            scheduleCoalescedSync()
        }
        return ok
    }

    private fun scheduleAutoSync() {
        cancelAutoSync()
        if (!CorpusStore.autoSync(context) || server == null) return
        val runnable = Runnable {
            // 新连接发一次；已连接设备只推真正变化的增量（无变化时零帧）。
            autoSyncNewConnections()
            autoSyncConnectedChanges()
            scheduleAutoSync()
        }
        autoSyncRunnable = runnable
        main.postDelayed(runnable, AUTO_SYNC_INTERVAL_MS)
    }

    private fun cancelAutoSync() {
        autoSyncRunnable?.let { main.removeCallbacks(it) }
        autoSyncRunnable = null
    }

    private fun emitSyncStatus() {
        listener?.onSyncStatusChanged(syncStatus())
    }

    fun pair(peerKey: String, code: String, cb: (Boolean, String) -> Unit) {
        main.post {
            val peer = peersSnapshot.firstOrNull { it.key == peerKey }
            if (peer == null) {
                cb(false, "设备不在线")
                return@post
            }
            val normalized = DeviceCode.normalize(code)
            pairGeneration += 1
            val gen = pairGeneration
            expectedPairAccepts.add(peer.deviceID)
            pairCallbacks[peer.deviceID] = cb
            transmitPairRequest(peer, normalized, gen, sends = 0)
        }
    }

    // MARK: - pairRequest 重发（镜像桌面 pairResponseTimeout / pairMaxSends）

    private fun transmitPairRequest(peer: SyncPeer, code: String, gen: Int, sends: Int) {
        val done = sends + 1
        val env = buildPairRequest(peer, code)
        TcpSyncClient.send(env, peer.endpoint) { delivered ->
            main.post {
                if (gen != pairGeneration || !expectedPairAccepts.contains(peer.deviceID)) return@post
                if (!delivered) scheduleRetry(peer, code, gen, done, FAST_RETRY_MS)
            }
        }
        scheduleRetry(peer, code, gen, done, RESPONSE_TIMEOUT_MS)
    }

    private fun scheduleRetry(peer: SyncPeer, code: String, gen: Int, sends: Int, delayMs: Long) {
        cancelPendingRetry()
        val r = Runnable { retryIfNeeded(peer, code, gen, sends) }
        pendingRetry = r
        main.postDelayed(r, delayMs)
    }

    private fun retryIfNeeded(peer: SyncPeer, code: String, gen: Int, sends: Int) {
        pendingRetry = null
        if (gen != pairGeneration) return
        if (!expectedPairAccepts.contains(peer.deviceID)) return // 已收到 accept
        val fresh = peersSnapshot.firstOrNull { it.deviceID == peer.deviceID } ?: peer
        if (sends >= MAX_SENDS) {
            failPair(
                peer.deviceID,
                peer.name,
                "未收到桌面配对应答：请确认两端同一网络，且桌面已开启局域网同步",
            )
            return
        }
        transmitPairRequest(fresh, code, gen, sends)
    }

    private fun cancelPendingRetry() {
        pendingRetry?.let { main.removeCallbacks(it) }
        pendingRetry = null
    }

    // MARK: - 入站分发

    private fun handleIncoming(env: SyncEnvelope) {
        when (env.kind) {
            SyncKinds.PAIR_REQUEST -> handlePairRequest(env)
            SyncKinds.PAIR_ACCEPT -> handlePairAccept(env)
            SyncKinds.PAIR_REJECT -> handlePairReject(env)
            SyncKinds.SNAPSHOT, SyncKinds.DELTA -> handleSnapshot(env)
            SyncKinds.TRANSFER_REQUEST -> handleTransfer(env)
            SyncKinds.TRANSFER_ACCEPT -> handleTransferReceipt(env, accepted = true)
            SyncKinds.TRANSFER_REJECT -> handleTransferReceipt(env, accepted = false)
            SyncKinds.ACK -> android.util.Log.i(
                "DurnSync",
                "收到 ${env.deviceName} 的同步回执：${env.note ?: ""}",
            )
            // transfer 等在后续任务处理；此处先忽略（保持不崩溃）
            else -> Unit
        }
    }

    /**
     * 接收桌面 snapshot/delta：验签 → 按本机范围过滤 → 按 SyncMerge 合并落地 → 回 ACK。
     * 与桌面 `handleSnapshot` 的信任模型一致：唯一依据是配对派生的共享密钥 + HMAC。
     */
    private fun handleSnapshot(env: SyncEnvelope) {
        val device = PairedDeviceStore.all(context).firstOrNull { it.deviceID == env.deviceID }
        val trusted = device != null && device.trusted && device.securityKey.isNotEmpty() &&
            PairSecurity.verify(env, device.securityKey)
        if (!trusted) {
            val msg = "拒绝未配对设备的同步数据：${env.deviceName}"
            android.util.Log.w("DurnSync", "$msg kind=${env.kind} hasAuth=${env.auth != null}")
            logEvent(
                SyncLogKind.SYNC,
                env.deviceID,
                env.deviceName,
                SyncLogResult.REJECTED,
                "未配对或验签失败",
            )
            listener?.onSyncResult(false, msg)
            emitSyncStatus()
            return
        }
        if (!env.isValid) {
            // 与桌面一致：checksum 仅做完整性提示，鉴权已由 HMAC 完成，不因此丢弃。
            android.util.Log.w("DurnSync", "snapshot checksum mismatch from ${env.deviceName}")
        }
        val allowed = (CorpusStore.defaultScopes + SyncScopes.RECORDER).intersect(env.scopes.toSet())
        val filtered = env.records.filter { allowed.contains(it.scope) }
        // 已配对即互相信任：静默合并，不再逐次确认。
        val startedAt = System.currentTimeMillis()
        val msg = applyIncoming(filtered)
        val elapsed = System.currentTimeMillis() - startedAt
        val incremental = env.kind == SyncKinds.DELTA
        PairedDeviceStore.upsert(context, device!!.copy(lastSeen = nowSeconds()))
        sendSyncAck(env.deviceName, env.deviceID, device, filtered.size)
        android.util.Log.i(
            "DurnSync",
            "${if (incremental) "delta" else "snapshot"} from ${env.deviceName} " +
                "scopes=${env.scopes} records=${env.records.size} -> $msg",
        )
        logEvent(
            SyncLogKind.SYNC,
            env.deviceID,
            env.deviceName,
            SyncLogResult.SUCCESS,
            SyncLogSummary.sync(filtered.size, elapsed, incremental),
            recordCount = filtered.size,
            durationMs = elapsed,
            incremental = incremental,
        )
        listener?.onPairedChanged(PairedDeviceStore.all(context))
        listener?.onSyncResult(true, msg)
        emitSyncStatus()
    }

    /**
     * 落地一批远端记录：语料走 CorpusStore（冲突保留双份），录音笔记走 RecorderStore。
     * 返回给用户看的中文结果摘要。
     */
    private fun applyIncoming(records: List<SyncRecord>): String {
        val recorderRecords = records.filter { it.scope == SyncScopes.RECORDER }
        val corpusRecords = records.filter { it.scope != SyncScopes.RECORDER }
        val result = CorpusStore.mergeRemote(context, corpusRecords)
        val recorderChanged = RecorderStore.applyRecords(context, recorderRecords, identity.deviceID)
        for (c in result.conflicts) {
            android.util.Log.w(
                "DurnSync",
                "conflict ${c.id}: 保留两份，远端存为 ${c.id}#remote-${c.remote.deviceID.take(8)}",
            )
        }
        if (recorderChanged > 0) listener?.onRecorderChanged()
        return "已合并 ${result.appliedRemote} 条，保留本地 ${result.keptLocal} 条，" +
            "冲突 ${result.conflicts.size} 条，录音笔记 $recorderChanged 条"
    }

    // MARK: - 录音笔记（Task 8）

    fun recorderNotes(): List<RecorderNote> = RecorderStore.notes(context)

    /**
     * 录音结束后保存笔记：id 由调用方传入（与音频文件名一致），createdAt 首次写入后不再变化，
     * 与桌面 `DurnRecorderSyncBridge` 的 updatedAt = createdAt 语义一致。
     */
    fun saveRecorderNote(
        id: String,
        title: String,
        durationSeconds: Double,
        audioFileName: String,
        transcript: String,
        asrStatus: String,
    ): String {
        val existing = RecorderStore.notes(context).firstOrNull { it.id == id }
        val note = RecorderNote(
            id = id,
            title = title.ifEmpty { "录音笔记" },
            createdAt = existing?.createdAt ?: nowSeconds(),
            duration = durationSeconds,
            audioFileName = audioFileName,
            transcript = transcript,
            asrStatus = asrStatus,
            sourceDeviceID = existing?.sourceDeviceID,
        )
        RecorderStore.save(context, note)
        main.post {
            listener?.onRecorderChanged()
            emitSyncStatus()
        }
        return id
    }

    fun updateRecorderTranscript(id: String, transcript: String): Boolean {
        val ok = RecorderStore.updateTranscript(context, id, transcript)
        if (ok) main.post {
            listener?.onRecorderChanged()
            emitSyncStatus()
        }
        return ok
    }

    fun recorderAudioPath(id: String): String? {
        val note = RecorderStore.notes(context).firstOrNull { it.id == id } ?: return null
        return RecorderStore.audioFile(context, note.audioFileName)?.absolutePath
    }

    // MARK: - 剪贴板（Task 9）

    fun clipboardState(): ClipboardState = ClipboardState(
        autoSync = ClipboardStore.autoSync(context),
        entries = ClipboardStore.items(context),
        pendingText = pendingTransfer?.text ?: "",
        pendingPeer = pendingTransfer?.deviceName ?: "",
    )

    fun setClipboardAutoSync(enabled: Boolean) {
        main.post {
            ClipboardStore.setAutoSync(context, enabled)
            listener?.onClipboardChanged()
            emitSyncStatus()
        }
    }

    /** 点历史条目「复制」：写系统剪贴板（监听器会记历史并在自动同步开启时发桌面）。 */
    fun copyToClipboard(text: String) {
        main.post { writeSystemClipboard(text, suppressEcho = false) }
    }

    /** 手动把文本发到在线已配对设备；deviceID 非空时只发给该设备（桌面端按确认策略接收）。 */
    fun sendClipboard(text: String, deviceID: String? = null): String {
        val targets = onlinePairedPeers()
        if (text.isBlank()) return "没有可发送的文本"
        if (targets.isEmpty()) return "没有在线的已配对设备"
        if (!deviceID.isNullOrEmpty() && !targets.containsKey(deviceID)) {
            return "目标设备不在线或未配对"
        }
        var sent = 0
        var lastName = ""
        for ((id, peer) in targets) {
            if (!deviceID.isNullOrEmpty() && id != deviceID) continue
            val paired = PairedDeviceStore.all(context).firstOrNull { it.deviceID == id }
                ?: continue
            sendTransferRequest(peer, paired, text, MANUAL_CLIPBOARD_NOTE)
            sent += 1
            lastName = paired.name
        }
        val msg = if (!deviceID.isNullOrEmpty() && sent == 1) "已发送到 $lastName"
        else "已向 $sent 台设备发送剪贴板文本"
        listener?.onClipboardChanged()
        return msg
    }

    /** 删除一条剪贴板历史并通知 UI 刷新。 */
    fun deleteClipboardEntry(id: String): String {
        return if (ClipboardStore.remove(context, id)) {
            listener?.onClipboardChanged()
            "已删除"
        } else "记录不存在"
    }

    /** 确认或忽略「接收前确认」下的剪贴板传送。 */
    fun confirmPendingTransfer(accept: Boolean, cb: ((Boolean, String) -> Unit)? = null) {
        main.post {
            val pending = pendingTransfer
            if (pending == null) {
                cb?.invoke(false, "没有待确认的剪贴板内容")
                return@post
            }
            pendingTransfer = null
            if (accept) {
                applyReceivedClipboard(pending.text, pending.deviceName)
                sendTransferReceipt(pending.device, pending.channel, accept = true)
                val msg = "已接收 ${pending.deviceName} 的剪贴板内容"
                listener?.onSyncResult(true, msg)
                cb?.invoke(true, msg)
            } else {
                sendTransferReceipt(pending.device, pending.channel, accept = false)
                val msg = "已忽略 ${pending.deviceName} 的剪贴板内容"
                listener?.onSyncResult(true, msg)
                cb?.invoke(true, msg)
            }
            listener?.onClipboardChanged()
            emitSyncStatus()
        }
    }

    private fun startClipboardMonitor() {
        if (clipboardListener != null) return
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        val l = ClipboardManager.OnPrimaryClipChangedListener {
            val text = cm.primaryClip?.takeIf { it.itemCount > 0 }
                ?.getItemAt(0)?.coerceToText(context)?.toString()
            if (text.isNullOrBlank()) return@OnPrimaryClipChangedListener
            if (text == lastAppliedClipboard) {
                // 远端写入后系统可能回调多次；保持标记，直到用户真正换成别的文本。
                return@OnPrimaryClipChangedListener
            }
            lastAppliedClipboard = null
            ClipboardStore.add(context, text, "本机")
            main.post { listener?.onClipboardChanged() }
            if (ClipboardStore.autoSync(context)) {
                // 入队而不是直接发：对端不在线时保留，重连后补发，失败带原因可见。
                enqueueClipboard(text)
            }
        }
        cm.addPrimaryClipChangedListener(l)
        clipboardManager = cm
        clipboardListener = l
    }

    private fun stopClipboardMonitor() {
        clipboardListener?.let { clipboardManager?.removePrimaryClipChangedListener(it) }
        clipboardListener = null
        clipboardManager = null
    }

    private fun writeSystemClipboard(text: String, suppressEcho: Boolean = true) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        if (suppressEcho) lastAppliedClipboard = text
        cm.setPrimaryClip(ClipData.newPlainText("Durn", text))
    }

    private fun applyReceivedClipboard(text: String, deviceName: String) {
        writeSystemClipboard(text)
        ClipboardStore.add(context, text, "来自 $deviceName")
        listener?.onClipboardChanged()
    }

    private fun sendTransferRequest(
        peer: SyncPeer,
        paired: PairedDevice,
        text: String,
        note: String,
    ) {
        val id = identity
        val record = SyncRecord(
            id = "transfer_${UUID.randomUUID()}",
            scope = SyncScopes.CLIPBOARD,
            content = text,
            updatedAt = nowSeconds(),
            deviceID = id.deviceID,
        )
        sendTransferRecord(peer, paired, record, note)
    }

    private fun sendTransferRecord(
        peer: SyncPeer,
        paired: PairedDevice,
        record: SyncRecord,
        note: String,
    ) {
        val id = identity
        val env = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = SyncKinds.TRANSFER_REQUEST,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = peer.channel,
            scopes = listOf(SyncScopes.CLIPBOARD),
            records = listOf(record),
            note = note,
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum().let { PairSecurity.authenticate(it, paired.securityKey) }
        TcpSyncClient.send(env, peer.endpoint)
    }

    // MARK: - 剪贴板待投递队列（可靠性）

    /** 入队：每台已信任的配对设备各一条；离线保留 15 分钟，重连后补发。 */
    private fun enqueueClipboard(text: String) {
        val devices = PairedDeviceStore.all(context)
            .filter { it.trusted && it.securityKey.isNotEmpty() }
        if (devices.isEmpty()) {
            android.util.Log.i("DurnSync", "clipboard skipped: no paired device")
            return
        }
        val now = nowSeconds()
        val added = mutableListOf<PendingClip>()
        for (device in devices) {
            if (pendingClips.any { it.deviceID == device.deviceID && it.text == text }) continue
            added.add(
                PendingClip(
                    id = UUID.randomUUID().toString(),
                    deviceID = device.deviceID,
                    deviceName = device.name,
                    text = text,
                    createdAt = now,
                    expiresAt = now + ClipboardOutboxStore.TTL_SECONDS,
                    attempts = 0,
                    nextAttemptAt = now,
                    lastSentAt = 0.0,
                    lastError = "",
                ),
            )
        }
        if (added.isEmpty()) return
        pendingClips.addAll(added)
        if (pendingClips.size > ClipboardOutboxStore.MAX_ENTRIES) {
            pendingClips = pendingClips.takeLast(ClipboardOutboxStore.MAX_ENTRIES).toMutableList()
        }
        ClipboardOutboxStore.save(context, pendingClips)
        flushPendingClips()
    }

    /** 推进队列：过期判失败、到点重发、等回执超时重发。 */
    private fun flushPendingClips() {
        if (server == null || pendingClips.isEmpty()) return
        val now = nowSeconds()
        val keep = mutableListOf<PendingClip>()
        val toSend = mutableListOf<PendingClip>()
        val online = onlinePairedPeers()
        for (entry in pendingClips) {
            if (now >= entry.expiresAt) {
                val reason = if (entry.lastError.isEmpty()) "超过 15 分钟未送达" else "超过 15 分钟未送达：${entry.lastError}"
                reportClipFailure(entry, reason)
                continue
            }
            if (now < entry.nextAttemptAt) {
                keep.add(entry)
                continue
            }
            val peer = online[entry.deviceID]
            val paired = PairedDeviceStore.all(context).firstOrNull { it.deviceID == entry.deviceID }
            if (peer == null || paired == null || paired.securityKey.isEmpty()) {
                keep.add(entry.copy(nextAttemptAt = now + 2,
                    lastError = "设备不在线，等待重连后补发"))
                continue
            }
            var sendable = entry
            if (entry.lastSentAt > 0) {
                // 上一轮已写出帧却没有回执：按未送达重发，超过上限明确失败。
                val attempts = entry.attempts + 1
                if (attempts >= ClipboardOutboxStore.MAX_ATTEMPTS) {
                    reportClipFailure(entry.copy(attempts = attempts), "对端始终未回执")
                    continue
                }
                sendable = entry.copy(attempts = attempts, lastError = "对端未回执（第 $attempts 次）")
            }
            keep.add(sendable)
            toSend.add(sendable)
        }
        pendingClips = keep
        ClipboardOutboxStore.save(context, pendingClips)
        for (entry in toSend) {
            val peer = online[entry.deviceID] ?: continue
            val paired = PairedDeviceStore.all(context).firstOrNull { it.deviceID == entry.deviceID }
                ?: continue
            transmitClip(entry, peer, paired)
        }
    }

    private fun transmitClip(entry: PendingClip, peer: SyncPeer, paired: PairedDevice) {
        // 先认领再发送：2 秒节拍的队列 tick 不能把同一轮发送重发成多次。
        val claimIndex = pendingClips.indexOfFirst { it.id == entry.id }
        if (claimIndex >= 0) {
            pendingClips[claimIndex] = pendingClips[claimIndex].copy(
                nextAttemptAt = nowSeconds() + ClipboardOutboxStore.ACK_TIMEOUT_SECONDS,
                lastError = "发送中",
            )
            ClipboardOutboxStore.save(context, pendingClips)
        }
        val id = identity
        val record = SyncRecord(
            id = "transfer_${entry.id}",
            scope = SyncScopes.CLIPBOARD,
            content = entry.text,
            updatedAt = nowSeconds(),
            deviceID = id.deviceID,
        )
        val env = SyncEnvelope(
            messageID = entry.id,
            kind = SyncKinds.TRANSFER_REQUEST,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = peer.channel,
            scopes = listOf(SyncScopes.CLIPBOARD),
            records = listOf(record),
            note = AUTO_CLIPBOARD_NOTE,
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum().let { PairSecurity.authenticate(it, paired.securityKey) }
        android.util.Log.i("DurnSync", "send clipboard -> ${peer.endpoint} id=${entry.id.take(8)}")
        TcpSyncClient.send(env, peer.endpoint) { delivered ->
            main.post {
                val index = pendingClips.indexOfFirst { it.id == entry.id }
                if (index < 0) return@post
                val current = pendingClips[index]
                if (delivered) {
                    pendingClips[index] = current.copy(
                        lastSentAt = nowSeconds(),
                        nextAttemptAt = nowSeconds() + ClipboardOutboxStore.ACK_TIMEOUT_SECONDS,
                        lastError = "等待对端回执",
                    )
                } else {
                    val attempts = current.attempts + 1
                    if (attempts >= ClipboardOutboxStore.MAX_ATTEMPTS) {
                        pendingClips.removeAt(index)
                        reportClipFailure(current.copy(attempts = attempts), "网络发送失败（第 $attempts 次）")
                    } else {
                        pendingClips[index] = current.copy(
                            attempts = attempts,
                            lastSentAt = nowSeconds(),
                            nextAttemptAt = nowSeconds() + backoffSeconds(attempts),
                            lastError = "网络发送失败（第 $attempts 次）",
                        )
                    }
                }
                ClipboardOutboxStore.save(context, pendingClips)
                emitSyncStatus()
            }
        }
    }

    /** 回执：`ack:<投递ID>` / `reject:<投递ID>:<原因>`，与桌面端约定一致。 */
    private fun handleTransferReceipt(env: SyncEnvelope, accepted: Boolean) {
        val note = env.note ?: ""
        val prefix = if (accepted) "ack:" else "reject:"
        if (!note.startsWith(prefix)) {
            android.util.Log.i("DurnSync", "收到 ${env.deviceName} 的接收回执")
            return
        }
        val rest = note.removePrefix(prefix)
        val id = rest.substringBefore(":")
        val reason = rest.substringAfter(":", "").ifEmpty { "对端拒绝接收" }
        val index = pendingClips.indexOfFirst { it.id == id }
        if (index < 0) return
        val entry = pendingClips.removeAt(index)
        ClipboardOutboxStore.save(context, pendingClips)
        if (accepted) {
            clipboardDeliveredCount += 1
            lastClipboardError = ""
            logEvent(
                SyncLogKind.SYNC, entry.deviceID, entry.deviceName, SyncLogResult.SUCCESS,
                "剪贴板已送达", recordCount = 1,
            )
        } else {
            reportClipFailure(entry, reason)
        }
        emitSyncStatus()
    }

    /** 失败必须可见：日志 + 状态回调解说原因，绝不静默丢。 */
    private fun reportClipFailure(entry: PendingClip, reason: String) {
        clipboardFailedCount += 1
        lastClipboardError = reason
        val message = "${entry.deviceName} 的剪贴板内容未送达：$reason"
        android.util.Log.w("DurnSync", message)
        logEvent(
            SyncLogKind.SYNC, entry.deviceID, entry.deviceName, SyncLogResult.FAILURE,
            message, recordCount = 1,
        )
        listener?.onSyncResult(false, message)
    }

    private fun backoffSeconds(attempt: Int): Double =
        minOf(30.0, Math.pow(2.0, (attempt - 1).coerceAtLeast(0).toDouble()))

    private fun scheduleClipboardRetry() {
        stopClipboardRetryLoop()
        val runnable = object : Runnable {
            override fun run() {
                clipRetryRunnable = null
                flushPendingClips()
                scheduleClipboardRetry()
            }
        }
        clipRetryRunnable = runnable
        main.postDelayed(runnable, CLIP_RETRY_INTERVAL_MS)
    }

    private fun stopClipboardRetryLoop() {
        clipRetryRunnable?.let { main.removeCallbacks(it) }
        clipRetryRunnable = null
    }

    // MARK: - 隔空传送（Task 10）

    fun airTargets(): List<AirTarget> = onlinePairedPeers().mapNotNull { (deviceID, peer) ->
        val paired = PairedDeviceStore.all(context).firstOrNull { it.deviceID == deviceID } ?: return@mapNotNull null
        AirTarget(
            deviceID = deviceID,
            name = paired.name,
            model = paired.model,
            channel = peer.channel,
            peerKey = peer.key,
        )
    }

    fun airState(): AirState = AirState(
        sendingName = airSendingName,
        sentChunks = airSentChunks,
        totalChunks = airTotalChunks,
        pendingFileName = pendingFile?.name ?: "",
        pendingFileSize = pendingFile?.size ?: 0L,
        pendingFrom = pendingFile?.deviceName ?: "",
    )

    /** 发送文本（transferRequest + 单条 record，note=隔空传送）。 */
    fun sendAirText(text: String, deviceID: String?): String {
        if (text.isBlank()) return "请输入要传送的文本"
        val target = resolveAirTarget(deviceID) ?: return "没有在线的已配对设备"
        sendTransferRequest(target.first, target.second, text, AIR_TRANSFER_NOTE)
        return "已向 ${target.second.name} 发送文本"
    }

    /** 发送文件：512KB 分块 base64，每块一个 transferRequest，note 为 FileTransferMeta JSON。 */
    fun sendAirFile(path: String, deviceID: String?): String {
        val file = java.io.File(path)
        if (!file.isFile || file.length() <= 0) return "文件不存在或为空：$path"
        val target = resolveAirTarget(deviceID) ?: return "没有在线的已配对设备"
        val bytes = file.readBytes()
        val count = maxOf(1, (bytes.size + AirTransfer.CHUNK_BYTES - 1) / AirTransfer.CHUNK_BYTES)
        val transferID = UUID.randomUUID().toString()
        val name = file.name
        airSendingName = name
        airSentChunks = 0
        airTotalChunks = count
        main.post { listener?.onAirProgress(0, count, name, false) }
        for (i in 0 until count) {
            val start = i * AirTransfer.CHUNK_BYTES
            val end = minOf(start + AirTransfer.CHUNK_BYTES, bytes.size)
            val chunk = bytes.copyOfRange(start, end)
            val record = SyncRecord(
                id = "file_${transferID}_$i",
                scope = SyncScopes.CLIPBOARD,
                content = android.util.Base64.encodeToString(chunk, android.util.Base64.NO_WRAP),
                updatedAt = nowSeconds(),
                deviceID = identity.deviceID,
            )
            val meta = AirTransfer.FileMeta(
                name = name,
                size = bytes.size.toLong(),
                transferID = transferID,
                index = i,
                count = count,
            )
            sendTransferRecord(target.first, target.second, record, meta.toJson())
            airSentChunks = i + 1
            main.post { listener?.onAirProgress(i + 1, count, name, false) }
        }
        val msg = "已向 ${target.second.name} 发送文件 $name（${bytes.size} 字节，$count 块）"
        main.post {
            listener?.onAirProgress(count, count, name, true)
            listener?.onAirChanged()
        }
        android.util.Log.i("DurnSync", "$msg sha256=${AirTransfer.sha256(file)}")
        return msg
    }

    fun confirmPendingFile(accept: Boolean, cb: ((Boolean, String) -> Unit)? = null) {
        main.post {
            val pending = pendingFile
            if (pending == null) {
                cb?.invoke(false, "没有待确认的文件")
                return@post
            }
            pendingFile = null
            val device = PairedDeviceStore.all(context).firstOrNull { it.deviceID == pending.deviceID }
            if (accept) {
                try {
                    val (shown, sha) = AirTransfer.saveToDownloads(context, pending.file, pending.name)
                    runCatching { pending.file.delete() }
                    device?.let { sendTransferReceipt(it, pending.channel, accept = true) }
                    val msg = "已保存 $shown（SHA-256 ${sha.take(16)}…）"
                    android.util.Log.i("DurnSync", "$msg sha256=$sha")
                    listener?.onSyncResult(true, msg)
                    cb?.invoke(true, msg)
                } catch (e: Exception) {
                    val msg = "文件 ${pending.name} 保存失败：${e.message}"
                    listener?.onSyncResult(false, msg)
                    cb?.invoke(false, msg)
                }
            } else {
                runCatching { pending.file.delete() }
                device?.let { sendTransferReceipt(it, pending.channel, accept = false) }
                val msg = "已拒绝 ${pending.deviceName} 的文件 ${pending.name}"
                listener?.onSyncResult(true, msg)
                cb?.invoke(true, msg)
            }
            listener?.onAirChanged()
            emitSyncStatus()
        }
    }

    private fun resolveAirTarget(deviceID: String?): Pair<SyncPeer, PairedDevice>? {
        val targets = onlinePairedPeers()
        if (targets.isEmpty()) return null
        val chosen = if (deviceID.isNullOrEmpty()) targets.entries.first()
        else targets.entries.firstOrNull { it.key == deviceID } ?: return null
        val paired = PairedDeviceStore.all(context)
            .firstOrNull { it.deviceID == chosen.key } ?: return null
        return chosen.value to paired
    }

    private fun handleFileChunk(env: SyncEnvelope, meta: AirTransfer.FileMeta, device: PairedDevice) {
        val b64 = env.records.firstOrNull()?.content ?: ""
        val bytes = runCatching {
            android.util.Base64.decode(b64, android.util.Base64.NO_WRAP)
        }.getOrNull()
        if (bytes == null) {
            listener?.onSyncResult(false, "收到 ${env.deviceName} 的文件分块但解码失败")
            return
        }
        val now = nowSeconds()
        synchronized(inboundFiles) {
            inboundFiles.entries.removeAll { now - it.value.firstSeen > 600 }
            val assembly = inboundFiles[meta.transferID] ?: InboundFile(
                name = meta.name,
                size = meta.size,
                count = meta.count,
                chunks = mutableMapOf(),
                deviceID = env.deviceID,
                deviceName = env.deviceName,
                channel = env.channel,
                firstSeen = now,
            )
            val updated = assembly.copy(
                name = meta.name,
                size = meta.size,
                count = meta.count,
                chunks = assembly.chunks.apply { put(meta.index, bytes) },
            )
            if (updated.chunks.size < updated.count) {
                inboundFiles[meta.transferID] = updated
                val received = updated.chunks.size
                listener?.onAirProgress(received, updated.count, updated.name, false)
                return
            }
            inboundFiles.remove(meta.transferID)
            PairedDeviceStore.upsert(context, device.copy(lastSeen = now))
            // 顺序拼接；缺失或大小不符绝不落盘。
            val data = java.io.ByteArrayOutputStream(updated.size.toInt())
            for (i in 0 until updated.count) {
                val piece = updated.chunks[i]
                if (piece == null) {
                    listener?.onSyncResult(false, "文件 ${updated.name} 分块缺失，接收失败")
                    return
                }
                data.write(piece)
            }
            val assembled = data.toByteArray()
            if (assembled.size.toLong() != updated.size) {
                val msg = "文件 ${updated.name} 大小不匹配（期望 ${updated.size}，实际 ${assembled.size}），接收失败"
                listener?.onSyncResult(false, msg)
                return
            }
            val temp = AirTransfer.writeIncoming(context, meta.transferID, updated.name, assembled)
            if (!CorpusStore.receiveConfirmation(context)) {
                try {
                    val (shown, sha) = AirTransfer.saveToDownloads(context, temp, updated.name)
                    runCatching { temp.delete() }
                    sendTransferReceipt(device, env.channel, accept = true, ackID = meta.transferID)
                    val msg = "已接收 ${env.deviceName} 的文件 $shown（SHA-256 ${sha.take(16)}…）"
                    android.util.Log.i("DurnSync", "$msg sha256=$sha")
                    listener?.onSyncResult(true, msg)
                } catch (e: Exception) {
                    listener?.onSyncResult(false, "文件 ${updated.name} 保存失败：${e.message}")
                }
            } else {
                pendingFile = PendingFile(
                    name = updated.name,
                    size = updated.size,
                    file = temp,
                    deviceID = env.deviceID,
                    deviceName = env.deviceName,
                    channel = env.channel,
                )
                listener?.onSyncResult(true, "已收齐 ${env.deviceName} 的文件 ${updated.name}，等待确认保存")
            }
            listener?.onAirProgress(updated.count, updated.count, updated.name, true)
            listener?.onAirChanged()
            emitSyncStatus()
        }
    }

    private fun sendTransferReceipt(
        device: PairedDevice,
        channel: String,
        accept: Boolean,
        ackID: String? = null,
        reason: String? = null,
    ) {
        val peer = peersSnapshot.firstOrNull { it.deviceID == device.deviceID } ?: return
        val id = identity
        val note = when {
            ackID == null -> null
            accept -> "ack:$ackID"
            else -> "reject:$ackID:${reason ?: "对端拒绝接收"}"
        }
        val env = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = if (accept) SyncKinds.TRANSFER_ACCEPT else SyncKinds.TRANSFER_REJECT,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = channel,
            scopes = listOf(SyncScopes.CLIPBOARD),
            note = note,
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum().let { PairSecurity.authenticate(it, device.securityKey) }
        TcpSyncClient.send(env, peer.endpoint)
    }

    /** 接收桌面传送：剪贴板历史（自动同步 note）静默写入；手动/隔空传送仍需确认。 */
    private fun handleTransfer(env: SyncEnvelope) {
        val device = PairedDeviceStore.all(context).firstOrNull { it.deviceID == env.deviceID }
        val trusted = device != null && device.trusted && device.securityKey.isNotEmpty() &&
            PairSecurity.verify(env, device.securityKey)
        if (!trusted) {
            val msg = "拒绝未配对设备的传送内容：${env.deviceName}"
            android.util.Log.w("DurnSync", msg)
            logEvent(
                SyncLogKind.SYNC,
                env.deviceID,
                env.deviceName,
                SyncLogResult.REJECTED,
                "未配对或验签失败",
            )
            listener?.onSyncResult(false, msg)
            return
        }
        val text = env.records.firstOrNull()?.content ?: ""
        val fileMeta = AirTransfer.FileMeta.parse(env.note)
        if (fileMeta != null) {
            handleFileChunk(env, fileMeta, device!!)
            return
        }
        if (text.isBlank()) {
            listener?.onSyncResult(false, "收到空剪贴板内容，已忽略")
            return
        }
        PairedDeviceStore.upsert(context, device!!.copy(lastSeen = nowSeconds()))
        // 剪贴板历史自动同步：静默写入，不弹确认、不弹提示，不打断当前输入。
        if (env.note == AUTO_CLIPBOARD_NOTE) {
            if (!ClipboardStore.autoSync(context)) {
                // 用户已整体关闭剪贴板同步：明确回执拒绝，发送端能看到原因而不是一直等。
                sendTransferReceipt(device, env.channel, accept = false, ackID = env.messageID,
                    reason = "对端未开启剪贴板历史同步")
                logEvent(
                    SyncLogKind.SYNC,
                    env.deviceID,
                    env.deviceName,
                    SyncLogResult.REJECTED,
                    "已关闭剪贴板历史同步，未接收",
                    recordCount = 1,
                    incremental = true,
                )
                emitSyncStatus()
                return
            }
            val startedAt = System.currentTimeMillis()
            applyReceivedClipboard(text, env.deviceName)
            sendTransferReceipt(device, env.channel, accept = true, ackID = env.messageID)
            val elapsed = System.currentTimeMillis() - startedAt
            android.util.Log.i("DurnSync", "已静默接收 ${env.deviceName} 的剪贴板历史")
            logEvent(
                SyncLogKind.SYNC,
                env.deviceID,
                env.deviceName,
                SyncLogResult.SUCCESS,
                "已静默接收剪贴板历史",
                recordCount = 1,
                durationMs = elapsed,
                incremental = true,
            )
            // 不调用 onSyncResult：静默同步，避免任何提示打断输入。
            emitSyncStatus()
            return
        }
        // 手动 / 隔空传送的文本：只做一次性确认，不影响已授权设备的静默同步。
        pendingTransfer = PendingTransfer(
            deviceID = env.deviceID,
            deviceName = env.deviceName,
            device = device,
            text = text,
            channel = env.channel,
        )
        logEvent(
            SyncLogKind.SYNC,
            env.deviceID,
            env.deviceName,
            SyncLogResult.SUCCESS,
            "已接收传送文本，等待确认",
            recordCount = 1,
        )
        listener?.onSyncResult(true, "收到 ${env.deviceName} 的传送内容，等待确认")
        listener?.onClipboardChanged()
        emitSyncStatus()
    }

    private fun sendSyncAck(
        peerName: String,
        peerDeviceID: String,
        device: PairedDevice,
        mergedCount: Int,
    ) {
        val peer = peersSnapshot.firstOrNull { it.deviceID == peerDeviceID } ?: return
        android.util.Log.i("DurnSync", "send syncAck -> $peerName merged=$mergedCount")
        val id = identity
        val ack = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = SyncKinds.ACK,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = SyncChannels.LAN,
            note = "已合并 $mergedCount 条记录",
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum().let { PairSecurity.authenticate(it, device.securityKey) }
        TcpSyncClient.send(ack, peer.endpoint)
    }

    /**
     * 反向配对：桌面端输入本机串码后发来 pairRequest。
     * 与桌面 handlePairRequest 的授权语义一致——串码本身就是双向授权凭证，
     * 校验通过即回 pairAccept（携带本机公钥），双方各自派生同一把共享密钥。
     */
    private fun handlePairRequest(env: SyncEnvelope) {
        val id = identity
        val expectedDigest = DeviceCode.digest(id.pairCode)
        val peerPub = env.senderPublicKey
        val key = if (env.note == expectedDigest && !peerPub.isNullOrEmpty()) {
            PairSecurity.sharedKey(id.privateKeyBase64, peerPub, id.deviceID, env.deviceID)
        } else null
        if (key == null) {
            val reason = when {
                env.note != expectedDigest -> "桌面输入的串码与本机不符"
                peerPub.isNullOrEmpty() -> "配对请求缺少安全公钥"
                else -> "未能派生安全密钥（X25519 协商失败）"
            }
            android.util.Log.w("DurnSync", "handlePairRequest rejected: note=${env.note} expected=$expectedDigest pubLen=${peerPub?.length ?: 0} reason=$reason detail=${PairSecurity.lastError}")
            sendPairReject(env)
            logEvent(
                SyncLogKind.AUTH,
                env.deviceID,
                env.deviceName,
                SyncLogResult.REJECTED,
                reason,
            )
            listener?.onPairResult(env.deviceID, env.deviceName, false, "拒绝配对：$reason")
            return
        }
        PairedDeviceStore.upsert(
            context,
            PairedDevice(
                deviceID = env.deviceID,
                name = env.deviceName,
                model = env.deviceModel,
                pairDigest = env.pairDigest,
                securityKey = key,
                trusted = true,
                lastSeen = nowSeconds(),
            ),
        )
        val accept = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = SyncKinds.PAIR_ACCEPT,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = env.channel.ifEmpty { SyncChannels.LAN },
            timestamp = nowSeconds(),
            checksum = 0uL,
            senderPublicKey = id.publicKeyBase64,
        ).withComputedChecksum()
        val peer = peersSnapshot.firstOrNull { it.deviceID == env.deviceID }
        if (peer != null) {
            TcpSyncClient.send(accept, peer.endpoint) { delivered ->
                android.util.Log.i("DurnSync", "pairAccept -> ${peer.endpoint} delivered=$delivered")
            }
        } else {
            android.util.Log.w("DurnSync", "pairAccept: peer endpoint unknown for ${env.deviceID}")
        }
        val msg = "已与 ${env.deviceName} 完成配对（桌面发起，已建立安全密钥）"
        logEvent(
            SyncLogKind.AUTH,
            env.deviceID,
            env.deviceName,
            SyncLogResult.SUCCESS,
            "已授权桌面端配对",
        )
        listener?.onPairedChanged(PairedDeviceStore.all(context))
        updateOnlineLog()
        listener?.onPairResult(env.deviceID, env.deviceName, true, msg)
    }

    private fun sendPairReject(env: SyncEnvelope) {
        val id = identity
        val reject = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = SyncKinds.PAIR_REJECT,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = env.channel.ifEmpty { SyncChannels.LAN },
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum()
        val peer = peersSnapshot.firstOrNull { it.deviceID == env.deviceID }
        if (peer != null) TcpSyncClient.send(reject, peer.endpoint)
    }

    private fun handlePairAccept(env: SyncEnvelope) {
        // 镜像桌面：只接受本机主动请求过的配对应答
        if (!expectedPairAccepts.remove(env.deviceID)) return
        val id = identity
        val peerPub = env.senderPublicKey
        val key = if (!peerPub.isNullOrEmpty()) {
            PairSecurity.sharedKey(id.privateKeyBase64, peerPub, id.deviceID, env.deviceID)
        } else null
        if (key == null) {
            failPair(env.deviceID, env.deviceName, "配对应答缺少公钥，未能建立安全密钥")
            return
        }
        PairedDeviceStore.upsert(
            context,
            PairedDevice(
                deviceID = env.deviceID,
                name = env.deviceName,
                model = env.deviceModel,
                pairDigest = env.pairDigest,
                securityKey = key,
                trusted = true,
                lastSeen = nowSeconds(),
            ),
        )
        val cb = pairCallbacks.remove(env.deviceID)
        cancelPendingRetry()
        val msg = "已与 ${env.deviceName} 完成配对（已建立安全密钥）"
        logEvent(
            SyncLogKind.AUTH,
            env.deviceID,
            env.deviceName,
            SyncLogResult.SUCCESS,
            "配对成功，已建立安全密钥",
        )
        listener?.onPairedChanged(PairedDeviceStore.all(context))
        updateOnlineLog()
        listener?.onPairResult(env.deviceID, env.deviceName, true, msg)
        cb?.invoke(true, msg)
        // 刚建立信任关系就是一条新连接：若开了自动同步，立即发一次（之后同一连接不再重复）。
        autoSyncNewConnections()
        emitSyncStatus()
    }

    private fun handlePairReject(env: SyncEnvelope) {
        if (!expectedPairAccepts.contains(env.deviceID)) return
        expectedPairAccepts.remove(env.deviceID)
        val cb = pairCallbacks.remove(env.deviceID)
        cancelPendingRetry()
        val msg = "桌面拒绝了配对：串码不匹配或连接码已过期"
        logEvent(
            SyncLogKind.AUTH,
            env.deviceID,
            env.deviceName,
            SyncLogResult.REJECTED,
            "串码不匹配或连接码已过期",
        )
        listener?.onPairResult(env.deviceID, env.deviceName, false, msg)
        cb?.invoke(false, msg)
    }

    private fun failPair(deviceID: String, name: String, message: String) {
        expectedPairAccepts.remove(deviceID)
        val cb = pairCallbacks.remove(deviceID)
        cancelPendingRetry()
        logEvent(
            SyncLogKind.AUTH,
            deviceID,
            name,
            SyncLogResult.FAILURE,
            "配对应答超时或失败",
        )
        listener?.onPairResult(deviceID, name, false, message)
        cb?.invoke(false, message)
    }

    // MARK: - 签名发送（配对后验证鉴权）

    /** 向已配对设备发一条正确签名的 ping，桌面会记录“收到 ping”。 */
    fun sendPing(deviceID: String): Boolean {
        return sendSigned(deviceID, SyncKinds.PING, badAuth = false)
    }

    /** 诊断：向已配对设备发一条错误签名的帧，桌面 isTrusted 应拒绝（TR-3.2 证据）。 */
    fun sendBadAuthProbe(deviceID: String): Boolean {
        return sendSigned(deviceID, SyncKinds.SNAPSHOT, badAuth = true)
    }

    private fun sendSigned(deviceID: String, kind: String, badAuth: Boolean): Boolean {
        val peer = peersSnapshot.firstOrNull { it.deviceID == deviceID } ?: return false
        val pd = PairedDeviceStore.all(context).firstOrNull { it.deviceID == deviceID } ?: return false
        val id = identity
        val key = if (badAuth) "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" else pd.securityKey
        val env = SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = kind,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = SyncChannels.LAN,
            timestamp = nowSeconds(),
            checksum = 0uL,
        ).withComputedChecksum().let { PairSecurity.authenticate(it, key) }
        android.util.Log.i(
            "DurnSync",
            "send $kind -> ${peer.endpoint} badAuth=$badAuth hasAuth=${env.auth != null}",
        )
        TcpSyncClient.send(env, peer.endpoint)
        return true
    }

    private fun buildPairRequest(peer: SyncPeer, code: String): SyncEnvelope {
        val id = identity
        return SyncEnvelope(
            messageID = UUID.randomUUID().toString(),
            kind = SyncKinds.PAIR_REQUEST,
            deviceID = id.deviceID,
            deviceName = id.deviceName,
            deviceModel = id.hardwareModel.ifEmpty { null },
            pairDigest = id.pairDigest,
            channel = peer.channel.ifEmpty { SyncChannels.LAN },
            note = DeviceCode.digest(code),
            timestamp = nowSeconds(),
            checksum = 0uL,
            senderPublicKey = id.publicKeyBase64,
            auth = null,
        ).withComputedChecksum()
    }

    private fun nowSeconds(): Double = System.currentTimeMillis() / 1000.0

    companion object {
        private const val RESPONSE_TIMEOUT_MS = 3_000L
        private const val FAST_RETRY_MS = 1_000L
        private const val MAX_SENDS = 3
        private const val AUTO_SYNC_INTERVAL_MS = 60_000L
        /** 本地连续编辑的合并窗口：窗口内多次变更只推一次增量。 */
        private const val COALESCE_WINDOW_MS = 1_500L
        /** 与桌面 `LocalSyncCoordinator.clipboardAutoSyncNote` 完全一致。 */
        private const val AUTO_CLIPBOARD_NOTE = "剪贴板自动同步"
        /** 剪贴板待发队列的重试节拍：设备重连 / 回执超时都靠它推进。 */
        private const val CLIP_RETRY_INTERVAL_MS = 2_000L
        private const val MANUAL_CLIPBOARD_NOTE = "剪贴板"
        /** 与桌面手动传送文本的 note 一致。 */
        private const val AIR_TRANSFER_NOTE = "隔空传送"
    }
}
