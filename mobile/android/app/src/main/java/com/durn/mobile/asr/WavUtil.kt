package com.durn.mobile.asr

import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile

/** 16k 单声道 PCM16 WAV 读写（sherpa-onnx 只接受 16k float 样本）。 */
object WavUtil {
    const val SAMPLE_RATE = 16000

    fun writePlaceholderHeader(out: FileOutputStream, sampleRate: Int = SAMPLE_RATE, channels: Int = 1) {
        val bits = 16
        val byteRate = sampleRate * channels * bits / 8
        val blockAlign = channels * bits / 8
        val header = ByteArray(44)
        putAscii(header, 0, "RIFF")
        putIntLE(header, 4, 0) // 稍后 patch
        putAscii(header, 8, "WAVE")
        putAscii(header, 12, "fmt ")
        putIntLE(header, 16, 16)
        putShortLE(header, 20, 1)
        putShortLE(header, 22, channels)
        putIntLE(header, 24, sampleRate)
        putIntLE(header, 28, byteRate)
        putShortLE(header, 32, blockAlign)
        putShortLE(header, 34, bits)
        putAscii(header, 36, "data")
        putIntLE(header, 40, 0) // 稍后 patch
        out.write(header)
    }

    /** 录音结束后把 RIFF/data 长度写回真实值。 */
    fun patchHeader(file: File) {
        if (!file.exists() || file.length() < 44) return
        RandomAccessFile(file, "rw").use { raf ->
            val total = raf.length()
            val dataBytes = (total - 44).coerceAtLeast(0)
            raf.seek(4)
            raf.write(intLE((total - 8).toInt()))
            raf.seek(40)
            raf.write(intLE(dataBytes.toInt()))
        }
    }

    data class Samples(val data: FloatArray, val sampleRate: Int)

    /** 读取 WAV；非 16k 时做线性重采样到 16k。 */
    fun read(file: File): Samples {
        val bytes = file.readBytes()
        require(bytes.size > 44) { "WAV 文件过短" }
        require(String(bytes, 0, 4) == "RIFF" && String(bytes, 8, 4) == "WAVE") { "不是 WAV 文件" }

        var sampleRate = SAMPLE_RATE
        var channels = 1
        var bits = 16
        var dataOffset = -1
        var dataLength = 0

        var offset = 12
        while (offset + 8 <= bytes.size) {
            val id = String(bytes, offset, 4)
            val size = getIntLE(bytes, offset + 4)
            val body = offset + 8
            when (id) {
                "fmt " -> {
                    channels = getShortLE(bytes, body + 2)
                    sampleRate = getIntLE(bytes, body + 4)
                    bits = getShortLE(bytes, body + 14)
                }
                "data" -> {
                    dataOffset = body
                    dataLength = size.coerceAtMost(bytes.size - body)
                }
            }
            offset = body + size + (size and 1)
        }
        require(dataOffset >= 0 && dataLength > 0) { "WAV 缺少 data 块" }
        require(bits == 16) { "仅支持 PCM16，当前 $bits bit" }

        val frames = dataLength / (2 * channels)
        val mono = FloatArray(frames)
        var p = dataOffset
        for (i in 0 until frames) {
            var acc = 0
            for (c in 0 until channels) {
                val s = getShortLE(bytes, p).toShort().toInt()
                p += 2
                acc += s
            }
            mono[i] = (acc.toFloat() / channels) / 32768f
        }
        if (sampleRate == SAMPLE_RATE) return Samples(mono, sampleRate)

        val ratio = SAMPLE_RATE.toDouble() / sampleRate
        val outLen = (mono.size * ratio).toInt()
        val out = FloatArray(outLen)
        for (i in 0 until outLen) {
            val src = i / ratio
            val i0 = src.toInt().coerceIn(0, mono.size - 1)
            val i1 = (i0 + 1).coerceAtMost(mono.size - 1)
            val frac = (src - i0).toFloat()
            out[i] = mono[i0] * (1 - frac) + mono[i1] * frac
        }
        return Samples(out, SAMPLE_RATE)
    }

    private fun putAscii(b: ByteArray, offset: Int, text: String) {
        for (i in text.indices) b[offset + i] = text[i].code.toByte()
    }

    private fun putIntLE(b: ByteArray, offset: Int, value: Int) {
        val v = intLE(value)
        System.arraycopy(v, 0, b, offset, 4)
    }

    private fun intLE(value: Int): ByteArray = byteArrayOf(
        (value and 0xff).toByte(),
        ((value shr 8) and 0xff).toByte(),
        ((value shr 16) and 0xff).toByte(),
        ((value shr 24) and 0xff).toByte(),
    )

    private fun putShortLE(b: ByteArray, offset: Int, value: Int) {
        b[offset] = (value and 0xff).toByte()
        b[offset + 1] = ((value shr 8) and 0xff).toByte()
    }

    private fun getIntLE(b: ByteArray, offset: Int): Int =
        (b[offset].toInt() and 0xff) or
            ((b[offset + 1].toInt() and 0xff) shl 8) or
            ((b[offset + 2].toInt() and 0xff) shl 16) or
            ((b[offset + 3].toInt() and 0xff) shl 24)

    private fun getShortLE(b: ByteArray, offset: Int): Int =
        (b[offset].toInt() and 0xff) or ((b[offset + 1].toInt() and 0xff) shl 8)
}
