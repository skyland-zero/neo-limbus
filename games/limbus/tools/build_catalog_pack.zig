//! Offline catalog image packer for Limbus Company (`NLCAT01` v1).
//!
//! Usage:
//!   zig build build-catalog-pack
//!   zig build build-catalog-pack -- [--catalog DIR] [--out FILE] [--check]
//!
//! Packs raw `.webp`/`.png` bytes from `games/limbus/assets/catalog/{sinners,identities,egos,icons}`
//! verbatim into a single indexed binary pack (`games/limbus/assets/limbus_catalog.bin`).
//! Zero re-encoding, zero resolution downscaling; skips `_meta/` and `manifest.json`.

const std = @import("std");
const catalog_pack = @import("catalog_pack");

const SUBDIRS = [_][]const u8{ "sinners", "identities", "egos", "icons" };

fn collectFiles(
    alloc: std.mem.Allocator,
    io: std.Io,
    catalog_root: []const u8,
    subdir: []const u8,
    out_items: *std.ArrayList(catalog_pack.PackItem),
) !void {
    const dir_path = try std.fs.path.join(alloc, &.{ catalog_root, subdir });
    defer alloc.free(dir_path);

    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        const kind = catalog_pack.ContentKind.fromPath(entry.name) orelse continue;
        const key = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ subdir, entry.name });
        const full = try std.fs.path.join(alloc, &.{ dir_path, entry.name });
        defer alloc.free(full);

        const data = try std.Io.Dir.cwd().readFileAlloc(io, full, alloc, .limited(8 << 20));
        try out_items.append(alloc, .{
            .key = key,
            .kind = kind,
            .data = data,
        });
    }
}

fn writeFileAtomic(io: std.Io, alloc: std.mem.Allocator, path: []const u8, body: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| {
        try cwd.createDirPath(io, parent);
    }
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp);

    var file = try cwd.createFile(io, tmp, .{ .truncate = true });
    errdefer {
        file.close(io);
        cwd.deleteFile(io, tmp) catch {};
    }
    try file.writeStreamingAll(io, body);
    file.close(io);
    try cwd.rename(tmp, cwd, path, io);
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;
    const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();

    const args = try init.minimal.args.toSlice(alloc);
    var catalog_dir: []const u8 = "games/limbus/assets/catalog";
    var out_path: []const u8 = "games/limbus/assets/" ++ catalog_pack.default_filename;
    var check_only = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--catalog") and i + 1 < args.len) {
            i += 1;
            catalog_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, args[i], "--check")) {
            check_only = true;
        } else if (std.mem.eql(u8, args[i], "--help") or std.mem.eql(u8, args[i], "-h")) {
            std.debug.print("Usage: build-catalog-pack [--catalog DIR] [--out FILE] [--check]\n", .{});
            return;
        }
    }

    var items: std.ArrayList(catalog_pack.PackItem) = .empty;
    for (SUBDIRS) |sd| {
        try collectFiles(alloc, io, catalog_dir, sd, &items);
    }
    if (items.items.len == 0) {
        std.debug.print("[build-catalog-pack] ERROR: no .webp/.png assets found under {s}\n", .{catalog_dir});
        std.process.exit(1);
    }

    const encoded = try catalog_pack.encodePack(alloc, items.items);

    if (check_only) {
        var loaded = catalog_pack.LoadedPack.openFile(alloc, io, out_path) catch |err| {
            std.debug.print("[build-catalog-pack] CHECK FAILED: cannot open {s}: {s}\n", .{ out_path, @errorName(err) });
            std.process.exit(1);
        };
        defer loaded.deinit(alloc);
        if (loaded.payload_hash != encoded.stats.payload_hash or loaded.entries.len != encoded.stats.entry_count) {
            std.debug.print(
                "[build-catalog-pack] CHECK FAILED: stale pack (disk count={d} hash={x:0>16}, src count={d} hash={x:0>16})\n",
                .{ loaded.entries.len, loaded.payload_hash, encoded.stats.entry_count, encoded.stats.payload_hash },
            );
            std.process.exit(1);
        }
        std.debug.print(
            "[build-catalog-pack] CHECK OK: {s} ({d} entries, index={d} B, total={d:.2} MiB)\n",
            .{ out_path, loaded.entries.len, loaded.index_buf.len, @as(f64, @floatFromInt(loaded.file_size)) / (1024.0 * 1024.0) },
        );
        return;
    }

    try writeFileAtomic(io, alloc, out_path, encoded.bytes);

    var verified = try catalog_pack.LoadedPack.openFile(alloc, io, out_path);
    defer verified.deinit(alloc);
    if (verified.entries.len != encoded.stats.entry_count or verified.payload_hash != encoded.stats.payload_hash) {
        std.debug.print("[build-catalog-pack] ERROR: round-trip verification failed!\n", .{});
        std.process.exit(1);
    }
    const sample_idx = [_]usize{ 0, verified.entries.len / 2, verified.entries.len - 1 };
    for (sample_idx) |si| {
        const e = verified.entries[si];
        const got = try verified.readEntryOwned(alloc, io, e);
        defer alloc.free(got);
        if (!std.mem.eql(u8, got, items.items[si].data)) {
            std.debug.print("[build-catalog-pack] ERROR: sample byte mismatch for {s}\n", .{e.key});
            std.process.exit(1);
        }
    }

    const elapsed_ms = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .awake).toNanoseconds() - t0)) / 1e6;
    std.debug.print(
        "[build-catalog-pack] Wrote {s} ({d} entries, index={d} B, payload={d:.2} MiB, total={d:.2} MiB, etag={s}) in {d:.0} ms\n",
        .{
            out_path,
            encoded.stats.entry_count,
            encoded.stats.index_bytes,
            @as(f64, @floatFromInt(encoded.stats.payload_bytes)) / (1024.0 * 1024.0),
            @as(f64, @floatFromInt(encoded.stats.total_bytes)) / (1024.0 * 1024.0),
            verified.etag(),
            elapsed_ms,
        },
    );
}
