package com.durn.sync

import android.util.Log
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors

/**
 * 局域网 TCP 发送端，与桌面端 LANTransport.connectAndSend 行为对齐：
 * - 每次发送新建一条 TCP 连接（非常驻）。
 * - connect 超时 3 秒（非阻塞 connect + poll，桌面用 poll 3000ms；此处用 Socket.connect(addr, 3000) 等价语义）。
 * - 本地网络首包偶发不可达时，同一帧在传输层先自动重试一次，间隔 0.3 秒。
 * - 帧格式：4 字节大端长度前缀 + JSON 正文（见 [Framing]），单帧 ≤ 8 MB。
 *
 * 仅依赖 java.net，不引入 android.*，因此可在 JVM 单测中用本地 ServerSocket 验证。
 * Bonjour/NSD 发现属于 Android 专属 API（NsdManager），见 LanDiscovery。
 */
object TcpSyncClient {
    private const val TAG = "DurnSync"
    const val CONNECT_TIMEOUT_MS = 3_000
    const val RETRY_DELAY_MS = 300

    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-sync-send").apply { isDaemon = true }
    }

    /** 异步发送：在后台线程建连+写帧，完成后回调（回调线程为后台线程，调用方负责切回主线程）。 */
    fun send(envelope: SyncEnvelope, endpoint: String, completion: ((Boolean) -> Unit)? = null) {
        val payload = envelope.toJson().toByteArray(Charsets.UTF_8)
        executor.execute {
            // 注意：不能写成 completion?.invoke(sendSync(...))。Kotlin 的 ?. 调用在接收者为 null 时
            // 不会求值实参，会导致没有 completion 的发送被整段跳过（真机验证）。
            val ok = sendSync(endpoint, payload)
            completion?.invoke(ok)
        }
    }

    /** 同步发送：解析 "host:port"，建连写帧，失败重试一次。阻塞调用，务必在后台线程调用。 */
    fun sendSync(endpoint: String, payload: ByteArray): Boolean {
        // 与桌面一致：按第一个冒号切分，host 不能为空，port 必须可解析为 Int。
        val parts = endpoint.split(":", limit = 2)
        if (parts.size != 2) {
            Log.w(TAG, "bad endpoint (parts=${parts.size}): '${endpoint}'")
            return false
        }
        val port = parts[1].toIntOrNull()
        if (port == null) {
            Log.w(TAG, "bad endpoint (port='${parts[1]}'): '${endpoint}'")
            return false
        }
        val host = parts[0]
        if (host.isEmpty()) {
            Log.w(TAG, "bad endpoint (empty host): '${endpoint}'")
            return false
        }
        return sendSync(host, port, payload)
    }

    /** 同步发送到指定 host:port。 */
    fun sendSync(host: String, port: Int, payload: ByteArray): Boolean {
        var ok = connectAndSendOnce(host, port, payload)
        if (!ok) {
            try {
                Thread.sleep(RETRY_DELAY_MS.toLong())
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
            ok = connectAndSendOnce(host, port, payload)
        }
        return ok
    }

    private fun connectAndSendOnce(host: String, port: Int, payload: ByteArray): Boolean {
        val frame = try {
            Framing.encode(payload) // > 8MB 抛 IllegalArgumentException → 视为发送失败
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "encode failed: $host:$port ${e.javaClass.simpleName}: ${e.message}")
            return false
        }
        val socket = Socket()
        return try {
            socket.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            val out = socket.getOutputStream()
            out.write(frame) // 阻塞 OutputStream.write(byte[]) 会写满全部字节或抛异常
            out.flush()
            Log.i(TAG, "sent bytes=${frame.size} -> $host:$port")
            true
        } catch (e: Exception) {
            Log.w(TAG, "send failed -> $host:$port ${e.javaClass.simpleName}: ${e.message}")
            false
        } finally {
            try {
                socket.close()
            } catch (_: IOException) {
                // ignore
            }
        }
    }
}
