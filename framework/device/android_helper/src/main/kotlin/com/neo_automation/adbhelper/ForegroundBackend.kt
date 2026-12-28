package com.neo_automation.adbhelper

import android.graphics.PixelFormat
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import com.neo_automation.adbhelper.third.DisplayManagerWrapper
import com.neo_automation.adbhelper.third.Workarounds

/**
 * 模拟器前台模式：只镜像 display 0 供采集，不创建承载游戏的虚拟屏，
 * 不改分辨率、不搬游戏；输入事件也发给 display 0。
 */
class ForegroundBackend(
    requestedWidth: Int,
    requestedHeight: Int,
    encoder: FrameEncoder,
) : ImageReaderBackend(
    HelperConfig.Mode.FOREGROUND,
    0,
    encoder,
) {
    override val width: Int get() = actualWidth
    override val height: Int get() = actualHeight
    private var actualWidth = requestedWidth
    private var actualHeight = requestedHeight
    private var display: VirtualDisplay? = null

    override fun start() {
        val info = DisplayManagerWrapper.displayInfo(0)
            ?: throw IllegalStateException("main display info unavailable")
        actualWidth = info.width
        actualHeight = info.height
        Workarounds.logInfo("foreground mirror ${actualWidth}x${actualHeight} rotation=${info.rotation}")
        super.start()
    }

    override fun createReader(width: Int, height: Int): ImageReader {
        try {
            display?.release()
        } catch (_: Throwable) {
        }
        display = null
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)
        try {
            val vd = DisplayManagerWrapper.createMirrorDisplay(
                "neo_automation_adb_helper_mirror",
                width,
                height,
                0,
                reader.surface,
            )
            display = vd
            Workarounds.logInfo(
                "foreground mirror display created id=${vd.display.displayId} ${width}x${height}",
            )
            return reader
        } catch (t: Throwable) {
            reader.close()
            throw IllegalStateException("foreground mirror display creation failed", t)
        }
    }

    override fun capture(): FrameData? {
        val info = DisplayManagerWrapper.displayInfo(0)
            ?: throw IllegalStateException("main display disappeared")
        if (info.width != actualWidth || info.height != actualHeight) {
            Workarounds.logInfo(
                "foreground display resized ${actualWidth}x${actualHeight} -> ${info.width}x${info.height}",
            )
            actualWidth = info.width
            actualHeight = info.height
            restartReader()
        }
        return super.capture()
    }

    override fun releaseSurface() {
        try {
            display?.release()
        } catch (_: Throwable) {
        }
        display = null
    }
}
