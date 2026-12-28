package com.neo_automation.adbhelper

import com.neo_automation.adbhelper.third.Workarounds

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
            pkg = parseForegroundPackage(output, display)
        }
        return pkg
    }

    /** 真机息屏/锁屏时先唤醒；安全锁屏无法绕过，由系统保持锁定。 */
    fun wake() {
        runCapture(arrayListOf("input", "keyevent", "224"), 8)
        try {
            runCapture(arrayListOf("wm", "dismiss-keyguard"), 8)
        } catch (_: Throwable) {
            // 没有 keyguard 的 ROM 会直接返回失败，忽略即可。
        }
        Workarounds.logInfo("wake display")
    }

    private var previousStayOn: String? = null

    fun keepAwake(enable: Boolean) {
        if (enable) {
            val current = readStayOn()
            if (previousStayOn == null) previousStayOn = current
            if (current != "7") {
                run(arrayListOf("settings", "put", "global", "stay_on_while_plugged_in", "7"), 8)
            }
        } else {
            val previous = previousStayOn
            if (previous != null) {
                restoreStayOn(previous)
                previousStayOn = null
            }
        }
        Workarounds.logInfo("keep_awake=$enable")
    }

    private fun readStayOn(): String {
        return runCapture(arrayListOf("settings", "get", "global", "stay_on_while_plugged_in"), 8).trim()
    }

    private fun restoreStayOn(previous: String) {
        if (previous.isEmpty() || previous == "null") {
            run(arrayListOf("settings", "delete", "global", "stay_on_while_plugged_in"), 8)
        } else {
            run(arrayListOf("settings", "put", "global", "stay_on_while_plugged_in", previous), 8)
        }
    }

    /** helper 退出/断线兜底恢复 stay-on，避免把用户设置永久改成 7。 */
    fun restoreKeepAwake() {
        val previous = previousStayOn ?: return
        try {
            restoreStayOn(previous)
        } catch (t: Throwable) {
            Workarounds.logWarn("restore stay_on failed: ${t.message}")
        } finally {
            previousStayOn = null
        }
    }

    private fun run(args: List<String>, timeoutSecs: Long): String {
        return ProcessRunner.run(args, timeoutSecs)
    }

    private fun runCapture(args: List<String>, timeoutSecs: Long): String = run(args, timeoutSecs)

    companion object {
        private val resumedRegex = Regex(
            """(?:ResumedActivity|topResumedActivity)[^\n]*?ActivityRecord\{[^}]*?\bu\d+\s+([A-Za-z0-9_.]+)/""",
        )
        private val pkgRegex = Regex(
            """(?:ResumedActivity|topResumedActivity|mResumedActivity|mCurrentFocus|mFocusedApp)[^\n]*?([A-Za-z0-9_.]+)\/([A-Za-z0-9_.$]+)""",
        )
        private val displaySectionRegex = Regex(
            """(?m)^\s*(?:Display #|Display: mDisplayId=)(\d+).*$""",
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
            val matches = displaySectionRegex.findAll(text).toList()
            val index = matches.indexOfFirst {
                it.groupValues[1].toIntOrNull() == displayId
            }
            if (index < 0) return text
            val start = matches[index].range.first
            val end = if (index + 1 < matches.size) matches[index + 1].range.first else text.length
            return text.substring(start, end)
        }

        private fun looksLikeError(output: String): Boolean {
            val lower = output.lowercase()
            return lower.contains("error:") || lower.contains("exception") ||
                lower.contains("does not exist") || lower.contains("unable to resolve")
        }
    }
}
