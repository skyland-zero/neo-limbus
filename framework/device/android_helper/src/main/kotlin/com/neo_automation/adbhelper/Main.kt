package com.neo_automation.adbhelper

import android.os.Looper
import com.neo_automation.adbhelper.third.Workarounds
import java.io.File
import java.security.MessageDigest

/**
 * app_process 入口：
 *   CLASSPATH=... app_process /system/bin com.neo_automation.adbhelper.Main \
 *     --socket neo_automation_adb_helper --mode foreground|offscreen
 */
object Main {
    private const val TAG = "neo_automation_helper"

    @JvmStatic
    fun main(args: Array<String>) {
        var status = 1
        try {
            val cfg = HelperConfig.parse(args)
            prepareMainLooper()
            Workarounds.apply()

            val encoder = FrameEncoder(cfg.jpegQuality)
            val backend: CaptureBackend = when (cfg.mode) {
                HelperConfig.Mode.OFFSCREEN -> OffscreenBackend(cfg.width, cfg.height, cfg.dpi, encoder)
                HelperConfig.Mode.FOREGROUND -> ForegroundBackend(cfg.width, cfg.height, encoder)
            }
            val injector = InputInjector { backend.displayId }
            val app = AppController { backend.displayId }
            val dexHash = dexSha256()

            backend.start()
            val server = HelperServer(cfg, backend, injector, app, dexHash)
            val thread = Thread({ server.run() }, "neo-helper-server")
            thread.isDaemon = false
            thread.start()

            Workarounds.logInfo("helper main loop started")
            Looper.loop()
            status = if (server.failed) 1 else 0
        } catch (t: Throwable) {
            android.util.Log.e(TAG, "helper fatal error", t)
            System.err.println(
                "E $TAG: ${t.javaClass.simpleName}: ${t.message}" +
                    (t.cause?.let { " (cause: ${it.javaClass.simpleName}: ${it.message})" } ?: ""),
            )
        } finally {
            System.exit(status)
        }
    }

    /** 与 host 侧 @embedFile 的 dex 做 SHA-256 比对，防止复用旧 app_process。 */
    private fun dexSha256(): ByteArray {
        return try {
            val classPath = System.getProperty("java.class.path") ?: return ByteArray(32)
            for (entry in classPath.split(File.pathSeparatorChar)) {
                val file = File(entry)
                if (file.isFile) {
                    return MessageDigest.getInstance("SHA-256").digest(file.readBytes())
                }
            }
            ByteArray(32)
        } catch (_: Throwable) {
            ByteArray(32)
        }
    }

    /** 与 scrcpy 一致：main looper 允许 quit，便于 SHUTDOWN / 看门狗退出。 */
    private fun prepareMainLooper() {
        Looper.prepare()
        synchronized(Looper::class.java) {
            val field = Looper::class.java.getDeclaredField("sMainLooper")
            field.isAccessible = true
            field.set(null, Looper.myLooper())
        }
    }
}
