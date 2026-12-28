package com.neo_automation.adbhelper

import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream

/** NEOA wire protocol（小端）。魔数 NEOA，版本 3。 */
object HelperProtocol {
    const val MAGIC = "NEOA"
    const val VERSION = 3
    const val DEX_HASH_BYTES = 32

    const val OP_CAPTURE = 1
    const val OP_TAP = 2
    const val OP_SWIPE = 3
    const val OP_TOUCH_DOWN = 4
    const val OP_TOUCH_MOVE = 5
    const val OP_TOUCH_UP = 6
    const val OP_KEY = 7
    const val OP_TEXT = 8
    const val OP_LAUNCH = 9
    const val OP_STOP = 10
    const val OP_FOREGROUND = 11
    const val OP_PING = 12
    const val OP_SHUTDOWN = 13
    const val OP_WAKE = 14
    const val OP_KEEP_AWAKE = 15

    const val STATUS_OK = 0
    const val STATUS_ERROR = 1
    const val STATUS_NO_FRAME = 2
}

class ProtoIO(input: InputStream, private val output: OutputStream) {
    private val src = input
    private val scratch = ByteArray(8)

    fun readU8(): Int {
        readFully(scratch, 1)
        return scratch[0].toInt() and 0xFF
    }

    fun readI32(): Int {
        readFully(scratch, 4)
        return (scratch[0].toInt() and 0xFF) or
            ((scratch[1].toInt() and 0xFF) shl 8) or
            ((scratch[2].toInt() and 0xFF) shl 16) or
            ((scratch[3].toInt() and 0xFF) shl 24)
    }

    fun readI64(): Long {
        readFully(scratch, 8)
        var v = 0L
        for (i in 0 until 8) {
            v = v or ((scratch[i].toLong() and 0xFFL) shl (8 * i))
        }
        return v
    }

    fun readF32(): Float = Float.fromBits(readI32())

    fun readBytes(max: Int): ByteArray {
        val n = readI32()
        if (n < 0 || n > max) throw EOFException("invalid length $n")
        val out = ByteArray(n)
        readFully(out, n)
        return out
    }

    fun readString(max: Int): String = String(readBytes(max), Charsets.UTF_8)

    fun writeU8(value: Int) {
        scratch[0] = value.toByte()
        output.write(scratch, 0, 1)
    }

    fun writeU16(value: Int) {
        scratch[0] = (value and 0xFF).toByte()
        scratch[1] = ((value ushr 8) and 0xFF).toByte()
        output.write(scratch, 0, 2)
    }

    fun writeI32(value: Int) {
        scratch[0] = (value and 0xFF).toByte()
        scratch[1] = ((value ushr 8) and 0xFF).toByte()
        scratch[2] = ((value ushr 16) and 0xFF).toByte()
        scratch[3] = ((value ushr 24) and 0xFF).toByte()
        output.write(scratch, 0, 4)
    }

    fun writeI64(value: Long) {
        for (i in 0 until 8) {
            scratch[i] = ((value ushr (8 * i)) and 0xFFL).toByte()
        }
        output.write(scratch, 0, 8)
    }

    fun writeBytes(bytes: ByteArray) {
        output.write(bytes)
    }

    fun writeString(value: String) {
        val bytes = value.toByteArray(Charsets.UTF_8)
        writeI32(bytes.size)
        writeBytes(bytes)
    }

    fun flush() {
        output.flush()
    }

    fun writeHandshake(mode: HelperConfig.Mode, displayId: Int, width: Int, height: Int, dexHash: ByteArray) {
        writeBytes(HelperProtocol.MAGIC.toByteArray(Charsets.US_ASCII))
        writeU16(HelperProtocol.VERSION)
        writeU8(mode.ordinal)
        writeU8(0)
        writeI32(displayId)
        writeI32(width)
        writeI32(height)
        val hash = if (dexHash.size == HelperProtocol.DEX_HASH_BYTES) {
            dexHash
        } else {
            ByteArray(HelperProtocol.DEX_HASH_BYTES)
        }
        writeBytes(hash)
    }

    fun writeStatus(status: Int, opcode: Int) {
        writeU8(status)
        writeU8(opcode)
        writeU8(0)
        writeU8(0)
    }

    fun writeError(opcode: Int, message: String?) {
        writeStatus(HelperProtocol.STATUS_ERROR, opcode)
        val text = (message ?: "unknown error").take(1024)
        val bytes = text.toByteArray(Charsets.UTF_8)
        writeI32(bytes.size)
        writeBytes(bytes)
    }

    private fun readFully(buf: ByteArray, len: Int) {
        var off = 0
        while (off < len) {
            val n = src.read(buf, off, len - off)
            if (n < 0) throw EOFException("connection closed")
            off += n
        }
    }
}
