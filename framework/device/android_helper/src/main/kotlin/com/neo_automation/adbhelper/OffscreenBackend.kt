package com.neo_automation.adbhelper

import android.graphics.PixelFormat
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import com.neo_automation.adbhelper.third.DisplayManagerWrapper
import com.neo_automation.adbhelper.third.Workarounds
import kotlin.math.max

/**
 * 真机离屏模式：创建 1920×1080 16:9 虚拟屏，游戏通过 `am start --display`
 * 启动到该屏；截图与输入都针对该虚拟屏。
 */
class OffscreenBackend(
    override val width: Int,
    override val height: Int,
    dpi: Int,
    encoder: FrameEncoder,
) : ImageReaderBackend(HelperConfig.Mode.OFFSCREEN, -1, encoder) {
    private val resolvedDpi: Int = if (dpi > 0) {
        dpi.coerceIn(80, 1000)
    } else {
        val main = DisplayManagerWrapper.displayInfo(0)
        if (main != null) {
            val scaled = main.densityDpi * max(width, height) / max(main.width, main.height)
            scaled.coerceIn(120, 480)
        } else {
            320
        }
    }
    private var display: VirtualDisplay? = null

    override fun createReader(width: Int, height: Int): ImageReader {
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)
        try {
            val vd = DisplayManagerWrapper.createDisplayWithFallback(
                "neo_automation_adb_helper",
                width,
                height,
                resolvedDpi,
                reader.surface,
            )
            display = vd
            activeDisplayId = vd.display.displayId
            Workarounds.logInfo(
                "offscreen display created id=$activeDisplayId ${width}x${height}@${resolvedDpi}",
            )
            return reader
        } catch (t: Throwable) {
            reader.close()
            throw IllegalStateException("offscreen virtual display creation failed", t)
        }
    }

    override fun releaseSurface() {
        try {
            display?.release()
        } catch (_: Throwable) {
        }
        display = null
        activeDisplayId = -1
    }

    override fun capture(): FrameData? {
        if (activeDisplayId < 0) throw IllegalStateException("offscreen display not created")
        if (DisplayManagerWrapper.displayInfo(activeDisplayId) == null) {
            throw IllegalStateException("offscreen display lost")
        }
        return super.capture()
    }
}
