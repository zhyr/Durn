package com.durn.sync

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.nio.charset.StandardCharsets

/**
 * 广播本机 `_durn-sync._tcp.` 服务，与桌面端 `LANTransport.start()` 的 publish 完全对齐：
 *  - 服务名 `Durn-<deviceID 前 8 位>`
 *  - TXT 记录键 `id`/`n`/`m`/`d`/`v`（值为 UTF-8 字节）
 *  - 端口 = [TcpSyncServer] 系统分配的监听端口
 *
 * 桌面端回发 pairAccept 时，需先通过 Bonjour 发现本机并拿到 endpoint——
 * 因此手机在配对期间必须持续广播（见 DurnSyncCoordinator）。
 */
class NsdAdvertiser(context: Context) {
    private val nsdManager =
        context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager

    private var listener: NsdManager.RegistrationListener? = null

    fun start(
        port: Int,
        deviceID: String,
        deviceName: String,
        hardwareModel: String,
        pairDigest: String,
    ) {
        stop()
        val info = NsdServiceInfo().apply {
            serviceName = "Durn-${deviceID.take(8)}"
            serviceType = NsdDiscovery.SERVICE_TYPE
            setPort(port)
            setAttribute("id", deviceID.toByteArray(StandardCharsets.UTF_8))
            setAttribute("n", deviceName.toByteArray(StandardCharsets.UTF_8))
            if (hardwareModel.isNotEmpty()) {
                setAttribute("m", hardwareModel.toByteArray(StandardCharsets.UTF_8))
            }
            setAttribute("d", pairDigest.toByteArray(StandardCharsets.UTF_8))
            setAttribute("v", "1".toByteArray(StandardCharsets.UTF_8))
        }
        val l = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) = Unit
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) = Unit
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
        }
        listener = l
        nsdManager.registerService(info, NsdManager.PROTOCOL_DNS_SD, l)
    }

    fun stop() {
        listener?.let { runCatching { nsdManager.unregisterService(it) } }
        listener = null
    }
}
