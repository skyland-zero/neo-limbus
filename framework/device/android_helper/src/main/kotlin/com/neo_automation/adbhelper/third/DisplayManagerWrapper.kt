package com.neo_automation.adbhelper.third

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.os.Build
import android.view.Surface
import java.lang.reflect.Constructor

@SuppressLint("PrivateApi", "DiscouragedPrivateApi")
object DisplayManagerWrapper {
    // 与 android.hardware.display.DisplayManager 内部常量保持一致。
    const val FLAG_PUBLIC = 1 shl 0
    const val FLAG_PRESENTATION = 1 shl 1
    const val FLAG_OWN_CONTENT_ONLY = 1 shl 3
    const val FLAG_SUPPORTS_TOUCH = 1 shl 6
    const val FLAG_ROTATES_WITH_CONTENT = 1 shl 7
    const val FLAG_DESTROY_CONTENT_ON_REMOVAL = 1 shl 8
    const val FLAG_TRUSTED = 1 shl 10
    const val FLAG_OWN_DISPLAY_GROUP = 1 shl 11
    const val FLAG_ALWAYS_UNLOCKED = 1 shl 12
    const val FLAG_TOUCH_FEEDBACK_DISABLED = 1 shl 13
    const val FLAG_OWN_FOCUS = 1 shl 14
    const val FLAG_DEVICE_DISPLAY_GROUP = 1 shl 15

    data class Info(
        val id: Int,
        val width: Int,
        val height: Int,
        val rotation: Int,
        val densityDpi: Int,
    )

    private val displayManagerClass = Class.forName("android.hardware.display.DisplayManagerGlobal")
    private val displayManager = displayManagerClass.getDeclaredMethod("getInstance").invoke(null)

    fun displayInfo(displayId: Int): Info? {
        return try {
            val obj = displayManagerClass
                .getMethod("getDisplayInfo", Int::class.javaPrimitiveType)
                .invoke(displayManager, displayId) ?: return null
            val cls = obj.javaClass
            Info(
                displayId,
                cls.getDeclaredField("logicalWidth").fieldValue(obj),
                cls.getDeclaredField("logicalHeight").fieldValue(obj),
                cls.getDeclaredField("rotation").fieldValue(obj),
                cls.getDeclaredField("logicalDensityDpi").fieldValue(obj),
            )
        } catch (_: Throwable) {
            null
        }
    }

    private fun java.lang.reflect.Field.fieldValue(target: Any): Int {
        isAccessible = true
        return getInt(target)
    }

    /**
     * 镜像主屏：android.hardware.display.DisplayManager 的隐藏静态方法
     * createVirtualDisplay(String, int, int, int displayIdToMirror, Surface)。
     */
    fun createMirrorDisplay(
        name: String,
        width: Int,
        height: Int,
        mirrorDisplayId: Int,
        surface: Surface,
    ): VirtualDisplay {
        val method = DisplayManager::class.java.getMethod(
            "createVirtualDisplay",
            String::class.java,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Surface::class.java,
        )
        method.isAccessible = true
        return method.invoke(null, name, width, height, mirrorDisplayId, surface) as VirtualDisplay
    }

    /** 新建独立虚拟屏（offscreen 真机模式）。 */
    fun createNewDisplay(
        name: String,
        width: Int,
        height: Int,
        dpi: Int,
        surface: Surface,
        flags: Int,
    ): VirtualDisplay {
        val ctor: Constructor<DisplayManager> = DisplayManager::class.java.getDeclaredConstructor(
            Context::class.java,
        )
        ctor.isAccessible = true
        val dm = ctor.newInstance(FakeContext.get())
        val method = DisplayManager::class.java.getMethod(
            "createVirtualDisplay",
            String::class.java,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Surface::class.java,
            Int::class.javaPrimitiveType,
        )
        method.isAccessible = true
        return method.invoke(dm, name, width, height, dpi, surface, flags) as VirtualDisplay
    }

    private fun baseFlags(): Int {
        return FLAG_PUBLIC or FLAG_PRESENTATION or FLAG_OWN_CONTENT_ONLY or
            FLAG_SUPPORTS_TOUCH or FLAG_ROTATES_WITH_CONTENT or FLAG_DESTROY_CONTENT_ON_REMOVAL
    }

    private fun modernTier33(): Int {
        return FLAG_TRUSTED or FLAG_OWN_DISPLAY_GROUP or FLAG_ALWAYS_UNLOCKED or
            FLAG_TOUCH_FEEDBACK_DISABLED
    }

    private fun modernTier34(): Int {
        return modernTier33() or FLAG_OWN_FOCUS or FLAG_DEVICE_DISPLAY_GROUP
    }

    /**
     * 按 scrcpy 的隐藏 API 用法创建独立虚拟屏。部分 ROM 会拒绝高版本 flag
     * （例如 OWN_CONTENT_ONLY / TRUSTED），逐级降级后仍失败则抛错，由上层报错。
     */
    fun createDisplayWithFallback(
        name: String,
        width: Int,
        height: Int,
        dpi: Int,
        surface: Surface,
    ): VirtualDisplay {
        var last: Throwable? = null
        val base = baseFlags()
        val tiers = if (Build.VERSION.SDK_INT >= 34) {
            intArrayOf(base or modernTier34(), base or modernTier33(), base)
        } else if (Build.VERSION.SDK_INT >= 33) {
            intArrayOf(base or modernTier33(), base)
        } else {
            intArrayOf(base)
        }
        for (flags in tiers) {
            try {
                return createNewDisplay(name, width, height, dpi, surface, flags)
            } catch (t: Throwable) {
                last = t
                Workarounds.logWarn("createVirtualDisplay flags=0x${flags.toString(16)} failed: ${t.message}")
            }
        }
        // 最后一级去掉 OWN_CONTENT_ONLY，兼容把既有任务搬入虚拟屏的 ROM。
        val relaxed = FLAG_PUBLIC or FLAG_PRESENTATION or FLAG_SUPPORTS_TOUCH or
            FLAG_ROTATES_WITH_CONTENT or FLAG_DESTROY_CONTENT_ON_REMOVAL
        try {
            return createNewDisplay(name, width, height, dpi, surface, relaxed)
        } catch (t: Throwable) {
            last = t
            Workarounds.logWarn("createVirtualDisplay relaxed failed: ${t.message}")
        }
        throw IllegalStateException("createVirtualDisplay failed", last)
    }
}
