package com.neo_automation.adbhelper.third

import android.annotation.SuppressLint
import android.content.Context
import android.os.SystemClock
import android.view.InputDevice
import android.view.InputEvent
import android.view.KeyEvent
import android.view.MotionEvent
import java.lang.reflect.Method

@SuppressLint("PrivateApi", "DiscouragedPrivateApi")
object InputManagerWrapper {
    private const val MODE_ASYNC = 0
    private const val MODE_WAIT_FOR_FINISH = 2

    private val manager: Any by lazy {
        val ctx = FakeContext.get()
        ctx.getSystemService(Context.INPUT_SERVICE)
            ?: throw IllegalStateException("InputManager service unavailable")
    }
    private val injectMethod: Method by lazy {
        manager.javaClass.getMethod(
            "injectInputEvent",
            InputEvent::class.java,
            Int::class.javaPrimitiveType,
        )
    }
    private val setDisplayIdMethod: Method? by lazy {
        try {
            InputEvent::class.java.getMethod("setDisplayId", Int::class.javaPrimitiveType).apply {
                isAccessible = true
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun setDisplay(event: InputEvent, displayId: Int): Boolean {
        val method = setDisplayIdMethod ?: return displayId == 0
        return try {
            method.invoke(event, displayId)
            true
        } catch (t: Throwable) {
            Workarounds.logWarn("setDisplayId($displayId) failed: ${t.message}")
            false
        }
    }

    fun inject(event: InputEvent, wait: Boolean): Boolean {
        return try {
            injectMethod.invoke(manager, event, if (wait) MODE_WAIT_FOR_FINISH else MODE_ASYNC) as Boolean
        } catch (t: Throwable) {
            val cause = t.cause ?: t
            Workarounds.logWarn("injectInputEvent failed: ${cause.javaClass.simpleName}: ${cause.message}")
            false
        }
    }

    fun touch(
        displayId: Int,
        action: Int,
        x: Float,
        y: Float,
        downTime: Long,
        eventTime: Long,
    ): Boolean {
        val event = MotionEvent.obtain(downTime, eventTime, action, x, y, 0)
        event.source = InputDevice.SOURCE_TOUCHSCREEN
        if (!setDisplay(event, displayId)) {
            event.recycle()
            return false
        }
        val ok = inject(event, wait = action != MotionEvent.ACTION_MOVE)
        event.recycle()
        return ok
    }

    fun key(displayId: Int, code: Int): Boolean {
        val downTime = SystemClock.uptimeMillis()
        val down = KeyEvent(downTime, downTime, KeyEvent.ACTION_DOWN, code, 0)
        val up = KeyEvent(downTime, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code, 0)
        val downDisplayOk = setDisplay(down, displayId)
        val upDisplayOk = setDisplay(up, displayId)
        if (!downDisplayOk || !upDisplayOk) return false
        val downOk = inject(down, true)
        val upOk = inject(up, true)
        return downOk && upOk
    }
}
