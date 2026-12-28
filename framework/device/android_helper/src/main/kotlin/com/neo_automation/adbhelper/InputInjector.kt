package com.neo_automation.adbhelper

import android.os.SystemClock
import android.view.MotionEvent
import com.neo_automation.adbhelper.third.InputManagerWrapper
import com.neo_automation.adbhelper.third.Workarounds
import java.util.concurrent.TimeUnit

class InputInjector(private val displayIdProvider: () -> Int) {
    private val lock = Any()
    private var downTime = 0L
    private var lastX = 0f
    private var lastY = 0f
    private var touching = false

    private fun displayId(): Int = displayIdProvider()

    private fun fail(message: String): Nothing = throw IllegalStateException(message)

    fun tap(x: Int, y: Int, holdMs: Int = 40) {
        synchronized(lock) {
            val id = displayId()
            releaseTouchIfNeeded(id)
            val down = SystemClock.uptimeMillis()
            if (!InputManagerWrapper.touch(id, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), down, down)) {
                fallbackTap(id, x, y, holdMs)
                return
            }
            touching = true
            lastX = x.toFloat()
            lastY = y.toFloat()
            downTime = down
            SystemClock.sleep(holdMs.coerceAtLeast(1).toLong())
            val up = SystemClock.uptimeMillis()
            if (!InputManagerWrapper.touch(id, MotionEvent.ACTION_UP, lastX, lastY, down, up)) {
                touching = false
                fail("tap ACTION_UP injection failed")
            }
            touching = false
        }
    }

    fun swipe(
        x1: Int,
        y1: Int,
        x2: Int,
        y2: Int,
        durationMs: Int,
        startHoldMs: Int = 0,
        endHoldMs: Int = 0,
    ) {
        synchronized(lock) {
            val id = displayId()
            releaseTouchIfNeeded(id)
            val duration = durationMs.coerceAtLeast(1)
            val down = SystemClock.uptimeMillis()
            if (!InputManagerWrapper.touch(id, MotionEvent.ACTION_DOWN, x1.toFloat(), y1.toFloat(), down, down)) {
                fallbackSwipe(id, x1, y1, x2, y2, duration)
                return
            }
            touching = true
            downTime = down
            lastX = x1.toFloat()
            lastY = y1.toFloat()
            if (startHoldMs > 0) SystemClock.sleep(startHoldMs.toLong())

            val steps = (duration / 16).coerceIn(4, 60)
            val started = SystemClock.uptimeMillis()
            var moved = true
            for (i in 1..steps) {
                val t = i.toFloat() / steps
                val x = x1 + ((x2 - x1) * t).toInt()
                val y = y1 + ((y2 - y1) * t).toInt()
                val target = started + (duration.toLong() * i / steps)
                val now = SystemClock.uptimeMillis()
                if (target > now) SystemClock.sleep(target - now)
                if (!InputManagerWrapper.touch(
                        id,
                        MotionEvent.ACTION_MOVE,
                        x.toFloat(),
                        y.toFloat(),
                        down,
                        SystemClock.uptimeMillis(),
                    )
                ) {
                    moved = false
                    break
                }
                lastX = x.toFloat()
                lastY = y.toFloat()
            }
            if (endHoldMs > 0) SystemClock.sleep(endHoldMs.toLong())
            val up = SystemClock.uptimeMillis()
            val upOk = InputManagerWrapper.touch(id, MotionEvent.ACTION_UP, lastX, lastY, down, up)
            touching = false
            if (!moved || !upOk) fail("swipe injection failed")
        }
    }

    fun touchDown(x: Int, y: Int) {
        synchronized(lock) {
            val id = displayId()
            releaseTouchIfNeeded(id)
            downTime = SystemClock.uptimeMillis()
            lastX = x.toFloat()
            lastY = y.toFloat()
            if (!InputManagerWrapper.touch(id, MotionEvent.ACTION_DOWN, lastX, lastY, downTime, downTime)) {
                // 没有可用的按住注入时直接报错，避免把按住退化成一次点击。
                fail("touch DOWN injection failed")
            }
            touching = true
        }
    }

    fun touchMove(x: Int, y: Int) {
        synchronized(lock) {
            if (!touching) fail("touch MOVE without DOWN")
            lastX = x.toFloat()
            lastY = y.toFloat()
            if (!InputManagerWrapper.touch(
                    displayId(),
                    MotionEvent.ACTION_MOVE,
                    lastX,
                    lastY,
                    downTime,
                    SystemClock.uptimeMillis(),
                )
            ) {
                fail("touch MOVE injection failed")
            }
        }
    }

    fun touchUp() {
        synchronized(lock) {
            if (!touching) return
            val id = displayId()
            val ok = InputManagerWrapper.touch(
                id,
                MotionEvent.ACTION_UP,
                lastX,
                lastY,
                downTime,
                SystemClock.uptimeMillis(),
            )
            touching = false
            if (!ok) fail("touch UP injection failed")
        }
    }

    fun cancel() {
        synchronized(lock) {
            if (!touching) return
            try {
                InputManagerWrapper.touch(
                    displayId(),
                    MotionEvent.ACTION_CANCEL,
                    lastX,
                    lastY,
                    downTime,
                    SystemClock.uptimeMillis(),
                )
            } catch (t: Throwable) {
                Workarounds.logWarn("touch CANCEL failed: ${t.message}")
            } finally {
                touching = false
            }
        }
    }

    fun key(code: Int) {
        synchronized(lock) {
            if (InputManagerWrapper.key(displayId(), code)) return
            runInput(displayId(), "keyevent", code.toString())
        }
    }

    fun text(value: String) {
        runInput(displayId(), "text", value)
    }

    private fun releaseTouchIfNeeded(id: Int) {
        if (!touching) return
        try {
            InputManagerWrapper.touch(
                id,
                MotionEvent.ACTION_CANCEL,
                lastX,
                lastY,
                downTime,
                SystemClock.uptimeMillis(),
            )
        } catch (_: Throwable) {
        }
        touching = false
    }

    private fun fallbackTap(id: Int, x: Int, y: Int, holdMs: Int) {
        if (holdMs > 250) {
            runInput(id, "swipe", x.toString(), y.toString(), x.toString(), y.toString(), holdMs.toString())
        } else {
            runInput(id, "tap", x.toString(), y.toString())
        }
    }

    private fun fallbackSwipe(id: Int, x1: Int, y1: Int, x2: Int, y2: Int, duration: Int) {
        runInput(
            id,
            "swipe",
            x1.toString(),
            y1.toString(),
            x2.toString(),
            y2.toString(),
            duration.toString(),
        )
    }

    /** 最终的设备端兜底：执行 `input [-d DISPLAY] ...`；失败则抛错，不静默吞掉。 */
    private fun runInput(displayId: Int, vararg args: String) {
        val command = ArrayList<String>(args.size + 3)
        command.add("input")
        if (displayId != 0) {
            command.add("-d")
            command.add(displayId.toString())
        }
        command.addAll(args)
        try {
            val process = ProcessBuilder(command)
                .redirectErrorStream(true)
                .start()
            val output = process.inputStream.readBytes().toString(Charsets.UTF_8)
            if (!process.waitFor(8, TimeUnit.SECONDS)) {
                process.destroyForcibly()
                fail("input command timeout: ${command.joinToString(" ")}")
            }
            if (process.exitValue() != 0) {
                val detail = output.trim()
                fail("input command failed (${process.exitValue()}): $detail")
            }
        } catch (t: IllegalStateException) {
            throw t
        } catch (t: Throwable) {
            fail("input command failed: ${t.javaClass.simpleName}: ${t.message}")
        }
    }
}
