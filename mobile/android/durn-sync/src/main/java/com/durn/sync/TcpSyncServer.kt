package com.durn.sync

import java.io.IOException
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 入站 TCP 监听，与桌面端 `LANTransport.acceptLoop` / `readFrame` 行为对齐：
 * - 绑定端口 0（系统分配），对外广播该端口（见 [NsdAdvertiser]）。
 * - 每条连接按 4 字节大端长度前缀读帧（[Framing]），解析为 [SyncEnvelope] 后回调。
 * - 桌面端每条连接写一帧即关；此处循环读到 EOF，兼容单帧/多帧。
 *
 * 仅依赖 java.net（不引 android.*），可在 JVM 单元测试中用本地 Socket 验证往返。
 */
fun interface IncomingEnvelopeListener {
    fun onEnvelope(envelope: SyncEnvelope, remoteHost: String)
}

class TcpSyncServer {
    private val running = AtomicBoolean(false)

    @Volatile
    private var serverSocket: ServerSocket? = null

    @Volatile
    var boundPort: Int = 0
        private set

    @Volatile
    private var listener: IncomingEnvelopeListener? = null

    private val acceptExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-sync-accept").apply { isDaemon = true }
    }
    private val handlerExecutor = Executors.newCachedThreadPool { r ->
        Thread(r, "durn-sync-handler").apply { isDaemon = true }
    }

    /** 启动监听，返回系统分配的端口；重复调用幂等。 */
    fun start(listener: IncomingEnvelopeListener): Int {
        if (running.getAndSet(true)) return boundPort
        this.listener = listener
        val ss = ServerSocket(0)
        serverSocket = ss
        boundPort = ss.localPort
        acceptExecutor.execute { acceptLoop(ss) }
        return boundPort
    }

    fun stop() {
        if (!running.getAndSet(false)) return
        listener = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        boundPort = 0
    }

    private fun acceptLoop(ss: ServerSocket) {
        while (running.get()) {
            val socket = try {
                ss.accept()
            } catch (_: IOException) {
                break
            }
            handlerExecutor.execute { handle(socket) }
        }
    }

    private fun handle(socket: Socket) {
        val remoteHost = socket.inetAddress?.hostAddress ?: ""
        android.util.Log.i("DurnSync", "tcp accepted from $remoteHost:${socket.port}")
        try {
            val input = socket.getInputStream()
            while (running.get()) {
                val body = Framing.readMessage(input) ?: break
                android.util.Log.i("DurnSync", "tcp frame bytes=${body.size}")
                val env = runCatching {
                    SyncEnvelope.fromJson(String(body, Charsets.UTF_8))
                }.onFailure {
                    android.util.Log.w("DurnSync", "tcp frame decode failed: ${it.message}")
                }.getOrNull() ?: continue
                android.util.Log.i("DurnSync", "tcp envelope kind=${env.kind} from=${env.deviceID}")
                listener?.onEnvelope(env, remoteHost)
            }
        } catch (e: IOException) {
            android.util.Log.w("DurnSync", "tcp io error: ${e.message}")
        } finally {
            runCatching { socket.close() }
        }
    }
}
