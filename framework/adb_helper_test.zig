//! 单元测试入口：NEOA 协议与 ADB helper 客户端。
//! 设备端 helper 需要真机/模拟器，集成测试仍由 AUTOMATION_ADB_TEST 门控。

const std = @import("std");

test {
    _ = @import("device/adb_helper_protocol.zig");
    _ = @import("device/adb_helper.zig");
    _ = @import("device/device_adb.zig");
}
