package com.neo_automation.adbhelper

import android.graphics.Bitmap
import android.media.Image
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

data class FrameData(val width: Int, val height: Int, val seq: Long, val jpeg: ByteArray)

class FrameEncoder(private val quality: Int) {
    private var bitmap: Bitmap? = null
    private var compact: ByteArray? = null
    private val out = ByteArrayOutputStream(256 * 1024)

    fun encode(image: Image, seq: Long): FrameData {
        val width = image.width
        val height = image.height
        val plane = image.planes[0]
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        require(pixelStride == 4) { "unsupported pixelStride=$pixelStride" }
        val rowBytes = width * 4
        val compactBuf = ensureCompact(width, height)
        val src = plane.buffer
        src.rewind()
        if (rowStride == rowBytes) {
            src.get(compactBuf, 0, rowBytes * height)
        } else {
            for (row in 0 until height) {
                src.position(row * rowStride)
                src.get(compactBuf, row * rowBytes, rowBytes)
            }
        }
        val bmp = ensureBitmap(width, height)
        // ImageReader RGBA_8888 的缓冲区与 Bitmap ARGB_8888 的
        // copyPixelsFromBuffer 内存序一致；不要交换 R/B（实测会红蓝反转）。
        bmp.copyPixelsFromBuffer(ByteBuffer.wrap(compactBuf))
        return compress(bmp, width, height, seq)
    }

    /** 新建虚拟屏尚无内容时 ImageReader 不产帧；返回一帧黑图保证握手/预览可用。 */
    fun encodeBlank(width: Int, height: Int, seq: Long): FrameData {
        val bmp = ensureBitmap(width, height)
        bmp.eraseColor(0xFF000000.toInt())
        return compress(bmp, width, height, seq)
    }

    private fun compress(bmp: Bitmap, width: Int, height: Int, seq: Long): FrameData {
        out.reset()
        check(bmp.compress(Bitmap.CompressFormat.JPEG, quality, out)) { "JPEG compress failed" }
        return FrameData(width, height, seq, out.toByteArray())
    }

    private fun ensureBitmap(width: Int, height: Int): Bitmap {
        val current = bitmap
        if (current != null && current.width == width && current.height == height) return current
        current?.recycle()
        val next = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bitmap = next
        return next
    }

    private fun ensureCompact(width: Int, height: Int): ByteArray {
        val need = width * height * 4
        val current = compact
        if (current != null && current.size == need) return current
        val next = ByteArray(need)
        compact = next
        return next
    }

    fun release() {
        bitmap?.recycle()
        bitmap = null
        compact = null
    }
}
