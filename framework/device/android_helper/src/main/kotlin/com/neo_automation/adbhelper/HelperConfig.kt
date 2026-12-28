package com.neo_automation.adbhelper

/** 启动参数。mode=foreground 时不创建承载游戏的虚拟屏；offscreen 时创建并托管游戏。 */
data class HelperConfig(
    val socketName: String,
    val mode: Mode,
    val width: Int,
    val height: Int,
    val dpi: Int,
    val jpegQuality: Int,
    val debug: Boolean,
) {
    enum class Mode { FOREGROUND, OFFSCREEN }

    companion object {
        fun parse(args: Array<String>): HelperConfig {
            var socket = "neo_automation_adb_helper"
            var mode = Mode.FOREGROUND
            var width = 1920
            var height = 1080
            var dpi = 0
            var quality = 92
            var debug = false
            var i = 0
            while (i < args.size) {
                when (args[i]) {
                    "--socket" -> if (i + 1 < args.size) socket = args[++i]
                    "--mode" -> if (i + 1 < args.size) {
                        mode = when (args[++i].lowercase()) {
                            "offscreen", "virtual", "background" -> Mode.OFFSCREEN
                            else -> Mode.FOREGROUND
                        }
                    }
                    "--width" -> if (i + 1 < args.size) width = args[++i].toIntOrNull() ?: width
                    "--height" -> if (i + 1 < args.size) height = args[++i].toIntOrNull() ?: height
                    "--dpi" -> if (i + 1 < args.size) dpi = args[++i].toIntOrNull() ?: dpi
                    "--quality" -> if (i + 1 < args.size) {
                        quality = (args[++i].toIntOrNull() ?: quality).coerceIn(1, 100)
                    }
                    "--debug" -> debug = true
                }
                i++
            }
            if (socket.isBlank()) socket = "neo_automation_adb_helper"
            return HelperConfig(
                socket,
                mode,
                width.coerceIn(64, 4096),
                height.coerceIn(64, 4096),
                dpi.coerceIn(0, 1000),
                quality,
                debug,
            )
        }
    }
}
