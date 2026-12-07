package com.durn.sync

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.util.Log

/**
 * 对等设备发现监听者。
 * 注意：回调发生在 NsdManager 的 binder 线程，调用方需自行切回主线程。
 */
interface PeerDiscoveryListener {
    fun onPeersChanged(peers: List<SyncPeer>)
}

/**
 * 基于 [NsdManager] 发现同网段桌面端广播的 `_durn-sync._tcp.` 服务，
 * 行为对齐桌面端 `LANTransport`：发现 → 解析地址 → 解析 TXT → 生成 [SyncPeer] 快照。
 *
 * 排除自身：按 deviceID（TXT `id`）与本地设备 ID 比较，避免把自己广播的服务加入列表。
 *
 * 运行时发现/解析行为需真机或模拟器验证（归入 Task 3 TR-3.1）；TXT 解析逻辑抽出为
 * [parseTxtPeer]，已有 JVM 单元测试覆盖其与桌面的一致性。
 */
class NsdDiscovery(
    context: Context,
    private val localDeviceID: String,
) {
    private val nsdManager: NsdManager =
        context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager

    private val peers = LinkedHashMap<String, SyncPeer>()
    private var listener: PeerDiscoveryListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    /** 正在解析中的服务名：同一服务不重复并发解析。 */
    private val resolving = HashSet<String>()

    @Synchronized
    fun start(listener: PeerDiscoveryListener) {
        if (discoveryListener != null) return
        this.listener = listener
        peers.clear()
        resolving.clear()
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                Log.i(TAG, "discovery started: $serviceType")
            }
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                Log.i(TAG, "service found: ${serviceInfo.serviceName} / ${serviceInfo.serviceType}")
                resolve(serviceInfo)
            }
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                Log.i(TAG, "service lost: ${serviceInfo.serviceName}")
                removeByName(serviceInfo.serviceName)
            }
            override fun onDiscoveryStopped(serviceType: String) {
                Log.i(TAG, "discovery stopped: $serviceType")
            }
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.e(TAG, "startDiscovery failed: $serviceType code=$errorCode")
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.e(TAG, "stopDiscovery failed: $serviceType code=$errorCode")
            }
        }
        discoveryListener = l
        nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, l)
    }

    @Synchronized
    fun stop() {
        discoveryListener?.let { runCatching { nsdManager.stopServiceDiscovery(it) } }
        discoveryListener = null
        listener = null
        peers.clear()
        resolving.clear()
    }

    /**
     * 每个服务单独创建 ResolveListener：NsdManager 不允许同一个 listener 实例并发解析，
     * 复用会抛 "listener already in use"（真机验证），导致对端时有时无。
     */
    private fun resolve(serviceInfo: NsdServiceInfo) {
        val name = serviceInfo.serviceName
        synchronized(this) {
            if (!resolving.add(name)) return
        }
        val resolveListener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                synchronized(this@NsdDiscovery) { resolving.remove(name) }
                Log.w(TAG, "resolve failed: ${info.serviceName} code=$errorCode")
            }

            override fun onServiceResolved(info: NsdServiceInfo) {
                synchronized(this@NsdDiscovery) { resolving.remove(name) }
                // 桌面端蓝牙通道（MultipeerConnectivity）会用相同 TXT id/n/m/d 广播同类型服务，
                // 但不带 v=1 标记，且端口不是 TCP 帧协议。这里只接受局域网通道，
                // 避免同一 deviceID 被覆盖后把帧发到 MultipeerConnectivity 的端口。
                val version = info.attributes["v"]?.toString(Charsets.UTF_8)
                if (version != "1") {
                    Log.i(TAG, "skip non-LAN service: ${info.serviceName} v=$version")
                    return
                }
                val host = info.host?.hostAddress ?: return
                val port = info.port
                if (port <= 0) return
                val peer = parseTxtPeer(info.serviceName, host, port, info.attributes)
                Log.i(TAG, "resolved: ${info.serviceName} -> $host:$port id=${peer.deviceID}")
                if (peer.deviceID == localDeviceID) return // 排除自身
                synchronized(this@NsdDiscovery) {
                    peers[peer.key] = peer
                    publishLocked()
                }
            }
        }
        runCatching { nsdManager.resolveService(serviceInfo, resolveListener) }
            .onFailure {
                synchronized(this) { resolving.remove(name) }
                Log.w(TAG, "resolveService threw: ${it.message}")
            }
    }

    @Synchronized
    private fun removeByName(serviceName: String) {
        val it = peers.entries.iterator()
        while (it.hasNext()) {
            if (it.next().value.name == serviceName) it.remove()
        }
        publishLocked()
    }

    private fun publishLocked() {
        val snapshot = peers.values.sortedBy { it.name }
        listener?.onPeersChanged(snapshot)
    }

    companion object {
        private const val TAG = "DurnNsd"
        const val SERVICE_TYPE = "_durn-sync._tcp."
    }
}
