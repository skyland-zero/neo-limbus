package com.neo_automation.adbhelper

import java.util.concurrent.TimeUnit

/**
 * 设备端外部命令执行器：输出在独立线程读取，主线程只负责等待超时。
 * 直接把 stdout 读到 EOF 再 waitFor 会让超时参数失效，命令挂住时 helper
 * 也会一起卡死。
 */
object ProcessRunner {
    fun run(args: List<String>, timeoutSecs: Long): String {
        val process = ProcessBuilder(args)
            .redirectErrorStream(true)
            .start()
        val output = StringBuilder()
        var readFailure: Throwable? = null
        val reader = Thread({
            try {
                process.inputStream.bufferedReader(Charsets.UTF_8).use { input ->
                    val buf = CharArray(8192)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.appendRange(buf, 0, n)
                    }
                }
            } catch (t: Throwable) {
                readFailure = t
            }
        }, "neo-helper-exec-reader")
        reader.isDaemon = true
        reader.start()

        val finished = try {
            process.waitFor(timeoutSecs, TimeUnit.SECONDS)
        } catch (t: Throwable) {
            process.destroyForcibly()
            reader.join(1_000)
            throw IllegalStateException("command failed: ${args.joinToString(" ")}: ${t.message}", t)
        }
        if (!finished) {
            process.destroyForcibly()
            reader.join(1_000)
            throw IllegalStateException("command timeout: ${args.joinToString(" ")}")
        }
        reader.join(2_000)
        if (reader.isAlive) {
            process.destroyForcibly()
            reader.join(1_000)
        }
        val failure = readFailure
        if (failure != null) {
            throw IllegalStateException(
                "command output failed: ${args.joinToString(" ")}: ${failure.message}",
                failure,
            )
        }
        if (process.exitValue() != 0) {
            throw IllegalStateException(
                "command failed (${process.exitValue()}): ${args.joinToString(" ")}: " +
                    output.toString().trim().take(300),
            )
        }
        return output.toString()
    }
}
