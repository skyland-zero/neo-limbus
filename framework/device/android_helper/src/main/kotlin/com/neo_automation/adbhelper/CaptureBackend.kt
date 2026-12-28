package com.neo_automation.adbhelper

import android.graphics.PixelFormat
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.os.SystemClock
import com.neo_automation.adbhelper.third.Workarounds

interface CaptureBackend {
    val mode: HelperConfig.Mode
    val width: Int
    val height: Int
    val displayId: Int
    fun start()
    fun capture(): FrameData?
    fun stop()
}

/** 共用 ImageReader 队列：始终只保留最新一帧，请求到来时才编码。 */
abstract class ImageReaderBackend(
    final override val mode: HelperConfig.Mode,
    initialDisplayId: Int,
    protected val encoder: FrameEncoder,
) : CaptureBackend {
    protected var activeDisplayId: Int = initialDisplayId
    final override val displayId: Int get() = activeDisplayId

    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var reader: ImageReader? = null
    private val lock = Object()
    private var pending: Image? = null
    private var pendingSeq = 0L
    private var cached: FrameData? = null

    protected abstract fun createReader(width: Int, height: Int): ImageReader

    protected open fun releaseSurface() {}

    protected fun onReaderReady(reader: ImageReader) {
        this.reader = reader
        reader.setOnImageAvailableListener({ r ->
            val image = try {
                r.acquireLatestImage()
            } catch (_: Throwable) {
                null
            } ?: return@setOnImageAvailableListener
            synchronized(lock) {
                pending?.close()
                pending = image
                pendingSeq++
                lock.notifyAll()
            }
        }, handler)
    }

    override fun start() {
        val t = HandlerThread("neo-helper-capture", Process.THREAD_PRIORITY_URGENT_DISPLAY)
        t.start()
        thread = t
        handler = Handler(t.looper)
        onReaderReady(createReader(width, height))
    }

    protected fun restartReader() {
        closeReader()
        synchronized(lock) {
            cached = null
        }
        try {
            onReaderReady(createReader(width, height))
        } catch (t: Throwable) {
            throw IllegalStateException("capture backend restart failed", t)
        }
    }

    private fun closeReader() {
        synchronized(lock) {
            pending?.close()
            pending = null
        }
        reader?.setOnImageAvailableListener(null, null)
        reader?.close()
        reader = null
    }

    override fun capture(): FrameData? {
        val image: Image?
        val seq: Long
        synchronized(lock) {
            if (pending == null) {
                val deadline = SystemClock.uptimeMillis() + 500
                while (pending == null && cached == null) {
                    val left = deadline - SystemClock.uptimeMillis()
                    if (left <= 0) break
                    try {
                        lock.wait(left)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        break
                    }
                }
            }
            image = pending
            if (image == null) {
                if (cached != null) return cached
            }
            pending = null
            seq = pendingSeq
        }
        val img = image
        if (img == null) {
            val blank = try {
                encoder.encodeBlank(width, height, 0)
            } catch (t: Throwable) {
                Workarounds.logWarn("blank frame encode failed: ${t.javaClass.simpleName}: ${t.message}")
                return null
            }
            synchronized(lock) {
                if (cached == null) cached = blank
                return cached
            }
        }
        return try {
            val frame = encoder.encode(img, seq)
            synchronized(lock) {
                cached = frame
            }
            frame
        } catch (t: Throwable) {
            Workarounds.logWarn("frame encode failed: ${t.javaClass.simpleName}: ${t.message}")
            null
        } finally {
            img.close()
        }
    }

    override fun stop() {
        closeReader()
        thread?.quitSafely()
        thread = null
        handler = null
        releaseSurface()
        encoder.release()
        synchronized(lock) {
            cached = null
        }
    }
}
