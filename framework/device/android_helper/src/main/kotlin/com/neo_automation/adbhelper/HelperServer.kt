package com.neo_automation.adbhelper

import android.net.LocalServerSocket
import android.net.LocalSocket
import android.os.Looper
import android.os.SystemClock
import com.neo_automation.adbhelper.third.Workarounds
import java.io.EOFException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * NEOA 服务端：一次只服务一个主机连接；断线后继续 accept，方便主机重连。
 * 正常退出由主机发送 SHUTDOWN；主机崩溃时由空闲看门狗兜底退出。
 */
class HelperServer(
    private val cfg: HelperConfig,
    private val backend: CaptureBackend,
    private val injector: InputInjector,
    private val app: AppController,
    private val dexHash: ByteArray,
) {
    private val running = AtomicBoolean(false)
    private val shuttingDown = AtomicBoolean(false)
    private val startedAtMs = SystemClock.uptimeMillis()

    @Volatile
    private var clientOpen = false

    @Volatile
    private var lastClientClosedMs = 0L

    @Volatile
    private var serverSocket: LocalServerSocket? = null

    @Volatile
    var failed: Boolean = false
        private set

    fun run() {
        running.set(true)
        try {
            val server = LocalServerSocket(cfg.socketName)
            serverSocket = server
            startWatchdog()
            Workarounds.logInfo(
                "helper listening socket=${cfg.socketName} mode=${cfg.mode} " +
                    "display=${backend.displayId} ${backend.width}x${backend.height}",
            )
            while (running.get()) {
                val client = try {
                    server.accept()
                } catch (t: Throwable) {
                    if (!running.get()) break
                    Workarounds.logWarn("accept failed: ${t.message}")
                    SystemClock.sleep(200)
                    continue
                }
                clientOpen = true
                try {
                    handleClient(client)
                } finally {
                    clientOpen = false
                    lastClientClosedMs = SystemClock.uptimeMillis()
                    try {
                        client.close()
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (t: Throwable) {
            failed = true
            Workarounds.logWarn("helper server failed: ${t.javaClass.simpleName}: ${t.message}")
        } finally {
            shutdown()
        }
    }

    private fun handleClient(client: LocalSocket) {
        val io = try {
            ProtoIO(client.inputStream, client.outputStream)
        } catch (t: Throwable) {
            throw IllegalStateException("cannot open helper streams", t)
        }
        io.writeHandshake(cfg.mode, backend.displayId, backend.width, backend.height, dexHash)
        io.flush()
        injector.cancel()
        while (running.get()) {
            val op = try {
                io.readU8()
            } catch (_: EOFException) {
                return
            }
            try {
                dispatch(op, io)
            } catch (t: Throwable) {
                Workarounds.logWarn("op=$op failed: ${t.javaClass.simpleName}: ${t.message}")
                try {
                    io.writeError(op, t.message)
                } catch (_: Throwable) {
                    return
                }
            }
            io.flush()
        }
    }

    private fun dispatch(op: Int, io: ProtoIO) {
        when (op) {
            HelperProtocol.OP_CAPTURE -> capture(io)
            HelperProtocol.OP_TAP -> {
                val x = toPx(io.readF32(), backend.width)
                val y = toPx(io.readF32(), backend.height)
                val hold = io.readI32().coerceIn(1, 5000)
                injector.tap(x, y, hold)
                ok(io, op)
            }
            HelperProtocol.OP_SWIPE -> {
                val x1 = toPx(io.readF32(), backend.width)
                val y1 = toPx(io.readF32(), backend.height)
                val x2 = toPx(io.readF32(), backend.width)
                val y2 = toPx(io.readF32(), backend.height)
                val duration = io.readI32().coerceIn(1, 60_000)
                val startHold = io.readI32().coerceIn(0, 60_000)
                val endHold = io.readI32().coerceIn(0, 60_000)
                injector.swipe(x1, y1, x2, y2, duration, startHold, endHold)
                ok(io, op)
            }
            HelperProtocol.OP_TOUCH_DOWN -> {
                injector.touchDown(toPx(io.readF32(), backend.width), toPx(io.readF32(), backend.height))
                ok(io, op)
            }
            HelperProtocol.OP_TOUCH_MOVE -> {
                injector.touchMove(toPx(io.readF32(), backend.width), toPx(io.readF32(), backend.height))
                ok(io, op)
            }
            HelperProtocol.OP_TOUCH_UP -> {
                injector.touchUp()
                ok(io, op)
            }
            HelperProtocol.OP_KEY -> {
                val code = io.readI32()
                if (code < 0 || code > 1000) throw IllegalArgumentException("invalid keycode $code")
                injector.key(code)
                ok(io, op)
            }
            HelperProtocol.OP_TEXT -> {
                injector.text(io.readString(4096))
                ok(io, op)
            }
            HelperProtocol.OP_LAUNCH -> {
                app.launch(io.readString(256))
                ok(io, op)
            }
            HelperProtocol.OP_STOP -> {
                app.stop(io.readString(256))
                ok(io, op)
            }
            HelperProtocol.OP_FOREGROUND -> {
                val pkg = app.foregroundPackage()
                io.writeStatus(HelperProtocol.STATUS_OK, op)
                io.writeString(pkg)
            }
            HelperProtocol.OP_PING -> ok(io, op)
            HelperProtocol.OP_WAKE -> {
                app.wake()
                ok(io, op)
            }
            HelperProtocol.OP_KEEP_AWAKE -> {
                app.keepAwake(io.readI32() != 0)
                ok(io, op)
            }
            HelperProtocol.OP_SHUTDOWN -> {
                ok(io, op)
                io.flush()
                shutdown()
            }
            else -> throw IllegalArgumentException("unknown opcode $op")
        }
    }

    private fun capture(io: ProtoIO) {
        val frame = backend.capture()
        if (frame == null) {
            io.writeStatus(HelperProtocol.STATUS_NO_FRAME, HelperProtocol.OP_CAPTURE)
            return
        }
        io.writeStatus(HelperProtocol.STATUS_OK, HelperProtocol.OP_CAPTURE)
        io.writeI32(frame.width)
        io.writeI32(frame.height)
        io.writeI64(frame.seq)
        io.writeI32(frame.jpeg.size)
        io.writeBytes(frame.jpeg)
    }

    private fun ok(io: ProtoIO, op: Int) {
        io.writeStatus(HelperProtocol.STATUS_OK, op)
    }

    private fun toPx(value: Float, dim: Int): Int {
        if (dim <= 0 || !value.isFinite()) return 0
        val clamped = value.coerceIn(0.0f, 1.0f)
        return (clamped * dim).toInt().coerceIn(0, dim - 1)
    }

    private fun startWatchdog() {
        val t = Thread({
            while (running.get()) {
                SystemClock.sleep(5_000)
                if (!running.get()) return@Thread
                if (clientOpen) continue
                val now = SystemClock.uptimeMillis()
                val idleMs = if (lastClientClosedMs > 0) now - lastClientClosedMs else now - startedAtMs
                if (idleMs >= if (lastClientClosedMs > 0) 120_000 else 90_000) {
                    Workarounds.logWarn("helper idle for ${idleMs}ms, shutting down")
                    shutdown()
                    return@Thread
                }
            }
        }, "neo-helper-watchdog")
        t.isDaemon = true
        t.start()
    }

    private fun shutdown() {
        if (!shuttingDown.compareAndSet(false, true)) return
        running.set(false)
        Workarounds.logInfo("helper shutting down")
        try {
            injector.cancel()
        } catch (_: Throwable) {
        }
        try {
            app.restoreKeepAwake()
        } catch (_: Throwable) {
        }
        try {
            backend.stop()
        } catch (t: Throwable) {
            Workarounds.logWarn("backend stop failed: ${t.message}")
        }
        try {
            serverSocket?.close()
        } catch (_: Throwable) {
        }
        serverSocket = null
        val looper = Looper.myLooper() ?: Looper.getMainLooper()
        if (looper != null) {
            looper.quitSafely()
        }
    }
}
