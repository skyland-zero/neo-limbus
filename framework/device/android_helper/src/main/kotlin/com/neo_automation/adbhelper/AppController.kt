package com.neo_automation.adbhelper

import com.neo_automation.adbhelper.third.Workarounds
import java.util.concurrent.TimeUnit

/** 游戏启停与前台包查询：全部在设备端以 shell UID 执行。 */
class AppController(private val displayIdProvider: () -> Int) {
    fun launch(pkg: String) {
        if (pkg.isBlank()) throw IllegalArgumentException("package is empty")
        val display = displayIdProvider()
        val component = resolveLauncher(pkg)
        val args = arrayListOf(
            "am", "start",
            "--display", display.toString(),
        )
        if (component != null) {
            args.add("-n")
            args.add(component)
        } else {
            args.add("-a")
            args.add("android.intent.action.MAIN")
            args.add("-c")
            args.add("android.intent.category.LAUNCHER")
            args.add("-p")
            args.add(pkg)
        }
        val output = run(args, 15)
        if (looksLikeError(output)) {
            throw IllegalStateException("am start $pkg failed: ${output.trim().take(300)}")
        }
        Workarounds.logInfo("launch $pkg on display $display: ${output.lineSequence().firstOrNull() ?: "ok"}")
    }

    private fun resolveLauncher(pkg: String): String? {
        val resolveArgs = arrayListOf(
            "resolve-activity", "--brief",
            "-a", "android.intent.action.MAIN",
            "-c", "android.intent.category.LAUNCHER",
            "-p", pkg,
        )
        for (tool in listOf("cmd", "pm")) {
            val args = if (tool == "cmd") {
                arrayListOf("cmd", "package") + resolveArgs
            } else {
                arrayListOf("pm") + resolveArgs
            }
            val output = try {
                runCapture(args, 10)
            } catch (_: Throwable) {
                continue
            }
            for (line in output.lineSequence()) {
                val token = line.trim()
                if (token.contains('/') && token.startsWith("$pkg/")) return token
            }
        }
        return null
    }

    fun stop(pkg: String) {
        if (pkg.isBlank()) throw IllegalArgumentException("package is empty")
        val output = run(arrayListOf("am", "force-stop", pkg), 15)
        if (looksLikeError(output)) {
            throw IllegalStateException("am force-stop $pkg failed: ${output.trim().take(300)}")
        }
        Workarounds.logInfo("force-stop $pkg")
    }

    fun foregroundPackage(): String {
        val display = displayIdProvider()
        val args = arrayListOf("dumpsys", "activity", "activities")
        if (display != 0) {
            args.add("--display")
            args.add(display.toString())
        }
        var output = runCapture(args, 15)
        var pkg = parseForegroundPackage(output, display)
        if (pkg.isEmpty()) {
            output = runCapture(arrayListOf("dumpsys", "window"), 15)
            pkg = parseForegroundPackage(output, -1)
        }
        return pkg
    }

    private fun run(args: List<String>, timeoutSecs: Long): String {
        try {
            val process = ProcessBuilder(args)
                .redirectErrorStream(true)
                .start()
            val output = process.inputStream.readBytes().toString(Charsets.UTF_8)
            if (!process.waitFor(timeoutSecs, TimeUnit.SECONDS)) {
                process.destroyForcibly()
                throw IllegalStateException("command timeout: ${args.joinToString(" ")}")
            }
            if (process.exitValue() != 0) {
                throw IllegalStateException(
                    "command failed (${process.exitValue()}): ${args.joinToString(" ")}: ${output.trim().take(300)}",
                )
            }
            return output
        } catch (t: IllegalStateException) {
            throw t
        } catch (t: Throwable) {
            throw IllegalStateException("command failed: ${args.joinToString(" ")}: ${t.message}", t)
        }
    }

    private fun runCapture(args: List<String>, timeoutSecs: Long): String = run(args, timeoutSecs)

    companion object {
        private val resumedRegex = Regex(
            """(?:ResumedActivity|topResumedActivity)[^\n]*?ActivityRecord\{[^}]*?\bu\d+\s+([A-Za-z0-9_.]+)/""",
        )
        private val pkgRegex = Regex(
            """(?:ResumedActivity|topResumedActivity|mResumedActivity|mCurrentFocus|mFocusedApp)[^\n]*?([A-Za-z0-9_.]+)\/([A-Za-z0-9_.$]+)""",
        )

        fun parseForegroundPackage(text: String, displayId: Int = -1): String {
            val scoped = if (displayId >= 0) displaySection(text, displayId) else text
            // 虚拟屏上游戏的 ResumedActivity 才是判断依据；mCurrentFocus 可能仍是主屏 launcher。
            resumedRegex.find(scoped)?.groupValues?.getOrNull(1)?.takeIf { it.isNotEmpty() }?.let { return it }
            for (m in pkgRegex.findAll(scoped)) {
                val pkg = m.groupValues[1]
                if (pkg.isNotEmpty()) return pkg
            }
            return ""
        }

        private fun displaySection(text: String, displayId: Int): String {
            val marker = "Display #$displayId "
            val start = text.indexOf("\n$marker").let { if (it >= 0) it + 1 else text.indexOf(marker) }
            if (start < 0) return text
            val next = text.indexOf("\nDisplay #", start + marker.length)
            return if (next < 0) text.substring(start) else text.substring(start, next)
        }

        private fun looksLikeError(output: String): Boolean {
            val lower = output.lowercase()
            return lower.contains("error:") || lower.contains("exception") ||
                lower.contains("does not exist") || lower.contains("unable to resolve")
        }
    }
}
