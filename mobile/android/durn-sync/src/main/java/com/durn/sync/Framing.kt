package com.durn.sync

import java.io.EOFException
import java.io.InputStream

/**
 * 局域网传输分帧：4 字节大端长度前缀 + JSON 正文，与桌面端 LANTransport 一致。
 * 单条消息上限 8 MB（对齐桌面 MAX_PAYLOAD_BYTES）。
 */
object Framing {
    const val MAX_MESSAGE_SIZE = 8 * 1024 * 1024
    private const val HEADER_SIZE = 4

    fun encode(body: ByteArray): ByteArray {
        require(body.size <= MAX_MESSAGE_SIZE) {
            "message too large: ${body.size} > $MAX_MESSAGE_SIZE"
        }
        val out = ByteArray(HEADER_SIZE + body.size)
        val len = body.size
        out[0] = (len ushr 24 and 0xff).toByte()
        out[1] = (len ushr 16 and 0xff).toByte()
        out[2] = (len ushr 8 and 0xff).toByte()
        out[3] = (len and 0xff).toByte()
        System.arraycopy(body, 0, out, HEADER_SIZE, body.size)
        return out
    }

    /** 读取一条完整消息；流在头部前结束返回 null（正常 EOF），中途结束抛 EOFException。 */
    fun readMessage(input: InputStream): ByteArray? {
        val header = readFully(input, HEADER_SIZE) ?: return null
        val len = ((header[0].toInt() and 0xff) shl 24) or
            ((header[1].toInt() and 0xff) shl 16) or
            ((header[2].toInt() and 0xff) shl 8) or
            (header[3].toInt() and 0xff)
        require(len in 0..MAX_MESSAGE_SIZE) { "message length out of range: $len" }
        return readFully(input, len)
            ?: throw EOFException("unexpected EOF in message body (wanted $len bytes)")
    }

    private fun readFully(input: InputStream, n: Int): ByteArray? {
        if (n == 0) return ByteArray(0)
        val buf = ByteArray(n)
        var read = 0
        while (read < n) {
            val r = input.read(buf, read, n - read)
            if (r < 0) {
                return if (read == 0) null
                else throw EOFException("unexpected EOF: wanted $n, got $read")
            }
            read += r
        }
        return buf
    }
}
