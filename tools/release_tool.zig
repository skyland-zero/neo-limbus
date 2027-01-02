//! Release helper: keygen / sign / pack / make-installer.
//! Built as `automation-release-tool` (build target `release-tool`).

const std = @import("std");
const core = @import("updater_core");
const pkg = core.package;
const patch = core.patch;

const usage =
    \\usage:
    \\  automation-release-tool keygen <dir>                                write update.secret (seed) + update.pub (raw 32B) + print pub hex
    \\  automation-release-tool sign <manifest.json> <secret> <sig.out>
    \\  automation-release-tool pack <src_dir> <out.nfpkg> [--sevenzip <7z.exe>]
    \\  automation-release-tool unpack <pkg.nfpkg> <dst_dir>
    \\  automation-release-tool make-patch <old_dir> <new_dir> <out.nfpch> [--sevenzip <7z.exe>]
    \\  automation-release-tool apply-patch <patch.nfpch> <base_dir> <dst_dir>
    \\  automation-release-tool make-installer <stub.exe> <payload> <out-setup.exe> [--key <update.secret>]
    \\  automation-release-tool version <dst> <version> <build>
    \\
;

fn copyStream(io: std.Io, src: std.Io.File, dst: std.Io.File, hasher: ?*std.crypto.hash.sha2.Sha256, progress_bytes: ?*u64) !u64 {
    var rbuf: [64 * 1024]u8 = undefined;
    var fr = src.reader(io, &rbuf);
    var total: u64 = 0;
    while (true) {
        const n = fr.interface.readSliceShort(rbuf[0..]) catch return error.ReadFailed;
        if (n == 0) break;
        try dst.writeStreamingAll(io, rbuf[0..n]);
        if (hasher) |h| h.update(rbuf[0..n]);
        total += n;
        if (progress_bytes) |pb| pb.* += n;
    }
    return total;
}

fn collectDir(alloc: std.mem.Allocator, io: std.Io, root_dir: *std.Io.Dir, rel_prefix: []const u8, list: *std.ArrayList([]u8)) !void {
    var dir = try root_dir.openDir(io, if (rel_prefix.len == 0) "." else rel_prefix, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        const rel = if (rel_prefix.len == 0)
            try alloc.dupe(u8, entry.name)
        else
            try std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_prefix, entry.name });
        // Do not rely on `entry.kind` (may be .unknown on Windows); probe as directory first, then stat as file.
        if (root_dir.openDir(io, rel, .{ .iterate = true })) |sub0| {
            var sub_dir = sub0;
            sub_dir.close(io);
            defer alloc.free(rel);
            try collectDir(alloc, io, root_dir, rel, list);
        } else |_| {
            const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch {
                alloc.free(rel);
                continue;
            };
            if (st.kind == .file) {
                try list.append(alloc, rel);
            } else {
                alloc.free(rel);
            }
        }
    }
}

fn pathLess(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

const PackEntry = struct {
    path: []u8,
    size: u64,
    sha256: [32]u8,
};

fn cmdPack(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 3) return error.InvalidArgs;
    const src_dir = args[1];
    const out_path = args[2];
    var sevenzip: []const u8 = "C:\\Program Files\\7-Zip\\7z.exe";
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--sevenzip") and i + 1 < args.len) {
            i += 1;
            sevenzip = args[i];
        } else return error.InvalidArgs;
    }

    var root_dir = try std.Io.Dir.cwd().openDir(io, src_dir, .{ .iterate = true });
    defer root_dir.close(io);

    var list: std.ArrayList([]u8) = .empty;
    defer {
        for (list.items) |p| alloc.free(p);
        list.deinit(alloc);
    }
    try collectDir(alloc, io, &root_dir, "", &list);
    std.mem.sort([]u8, list.items, {}, pathLess);
    if (list.items.len == 0) return error.EmptySourceDir;

    const tmp_raw = try std.fmt.allocPrint(alloc, "{s}.raw.tmp", .{out_path});
    defer alloc.free(tmp_raw);
    const tmp_xz = try std.fmt.allocPrint(alloc, "{s}.xz.tmp", .{out_path});
    defer alloc.free(tmp_xz);
    defer std.Io.Dir.cwd().deleteFile(io, tmp_raw) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, tmp_xz) catch {};

    var entries: std.ArrayList(PackEntry) = .empty;
    defer {
        for (entries.items) |e| alloc.free(e.path);
        entries.deinit(alloc);
    }
    var uncompressed_total: u64 = 0;
    {
        const raw_file = try std.Io.Dir.cwd().createFile(io, tmp_raw, .{});
        defer raw_file.close(io);
        for (list.items) |rel| {
            const native = try pkg.allocatorToNativePath(alloc, rel);
            defer alloc.free(native);
            const full = try std.fs.path.join(alloc, &.{ src_dir, native });
            defer alloc.free(full);
            const sf = try std.Io.Dir.cwd().openFile(io, full, .{});
            defer sf.close(io);
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            const n = try copyStream(io, sf, raw_file, &hasher, null);
            var digest: [32]u8 = undefined;
            hasher.final(&digest);
            try entries.append(alloc, .{ .path = try alloc.dupe(u8, rel), .size = n, .sha256 = digest });
            uncompressed_total += n;
        }
    }

    // xz compress via 7-Zip (solid stream over the concatenated file bytes).
    const run = std.process.run(alloc, io, .{
        .argv = &.{ sevenzip, "a", "-txz", "-mx=7", "-mmt=off", "-y", tmp_xz, tmp_raw },
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    }) catch |err| {
        std.debug.print("failed to run 7-Zip ({s}): {s}\n", .{ sevenzip, @errorName(err) });
        return err;
    };
    defer alloc.free(run.stdout);
    defer alloc.free(run.stderr);
    switch (run.term) {
        .exited => |code| if (code != 0) {
            std.debug.print("7-Zip failed ({d}): {s}\n", .{ code, run.stderr });
            return error.SevenZipFailed;
        },
        else => return error.SevenZipFailed,
    }

    // Build index blob.
    var index: std.ArrayList(u8) = .empty;
    defer index.deinit(alloc);
    for (entries.items) |e| {
        if (e.path.len > std.math.maxInt(u16)) return error.PathTooLong;
        var len_buf: [2]u8 = undefined;
        std.mem.writeInt(u16, &len_buf, @intCast(e.path.len), .little);
        try index.appendSlice(alloc, &len_buf);
        try index.appendSlice(alloc, e.path);
        var size_buf: [8]u8 = undefined;
        std.mem.writeInt(u64, &size_buf, e.size, .little);
        try index.appendSlice(alloc, &size_buf);
        try index.appendSlice(alloc, &e.sha256);
    }

    const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer out_file.close(io);
    var hdr: [pkg.fixed_header_len]u8 = @splat(0);
    @memcpy(hdr[0..8], pkg.magic);
    std.mem.writeInt(u32, hdr[8..12], pkg.version, .little);
    std.mem.writeInt(u32, hdr[12..16], @intCast(entries.items.len), .little);
    std.mem.writeInt(u64, hdr[16..24], index.items.len, .little);
    std.mem.writeInt(u64, hdr[24..32], uncompressed_total, .little);
    try out_file.writeStreamingAll(io, &hdr);
    try out_file.writeStreamingAll(io, index.items);

    const xf = try std.Io.Dir.cwd().openFile(io, tmp_xz, .{});
    defer xf.close(io);
    const xz_len = try copyStream(io, xf, out_file, null, null);
    std.debug.print("[pack] {s}: entries={d} raw={d} index={d} xz={d} file={d}\n", .{
        out_path, entries.items.len, uncompressed_total, index.items.len, xz_len, pkg.fixed_header_len + index.items.len + xz_len,
    });
}

fn cmdKeygen(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 2) return error.InvalidArgs;
    const dir = args[1];
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const kp = std.crypto.sign.Ed25519.KeyPair.generate(io);
    const seed = kp.secret_key.seed();
    const pub_raw = kp.public_key.toBytes();
    const secret_path = try std.fs.path.join(alloc, &.{ dir, "update.secret" });
    defer alloc.free(secret_path);
    const pub_path = try std.fs.path.join(alloc, &.{ dir, "update.pub" });
    defer alloc.free(pub_path);
    {
        const f = try std.Io.Dir.cwd().createFile(io, secret_path, .{ .exclusive = false });
        defer f.close(io);
        try f.writeStreamingAll(io, &seed);
    }
    {
        const f = try std.Io.Dir.cwd().createFile(io, pub_path, .{ .exclusive = false });
        defer f.close(io);
        try f.writeStreamingAll(io, &pub_raw);
    }
    const hex = std.fmt.bytesToHex(pub_raw, .lower);
    std.debug.print("wrote {s} and {s}\npubkey_hex={s}\n", .{ secret_path, pub_path, hex });
}

fn cmdSign(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    _ = alloc;
    if (args.len < 4) return error.InvalidArgs;
    const manifest_bytes = std.Io.Dir.cwd().readFileAlloc(io, args[1], std.heap.page_allocator, .limited(16 * 1024 * 1024)) catch |err| {
        std.debug.print("read manifest {s}: {s}\n", .{ args[1], @errorName(err) });
        return err;
    };
    defer std.heap.page_allocator.free(manifest_bytes);
    var seed: [32]u8 = undefined;
    {
        const sf = try std.Io.Dir.cwd().openFile(io, args[2], .{});
        defer sf.close(io);
        const got = try sf.readPositionalAll(io, &seed, 0);
        if (got != 32) return error.InvalidSecretKey;
    }
    const kp = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed);
    const sig = try kp.sign(manifest_bytes, null);
    const sig_bytes = sig.toBytes();
    {
        const of = try std.Io.Dir.cwd().createFile(io, args[3], .{});
        defer of.close(io);
        try of.writeStreamingAll(io, &sig_bytes);
    }
    std.debug.print("[sign] {s} -> {s} (pub {x})\n", .{ args[1], args[3], kp.public_key.toBytes() });
}

fn cmdMakeInstaller(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 4) return error.InvalidArgs;
    const stub_path = args[1];
    const payload_path = args[2];
    const out_path = args[3];
    var key_path: ?[]const u8 = null;
    var i: usize = 4;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--key") and i + 1 < args.len) {
            i += 1;
            key_path = args[i];
        } else return error.InvalidArgs;
    }
    {
        const sf = try std.Io.Dir.cwd().openFile(io, stub_path, .{});
        defer sf.close(io);
        const of = try std.Io.Dir.cwd().createFile(io, out_path, .{});
        defer of.close(io);
        _ = try copyStream(io, sf, of, null, null);
    }
    const stub_size = (try std.Io.Dir.cwd().statFile(io, stub_path, .{})).size;
    const pf = try std.Io.Dir.cwd().openFile(io, payload_path, .{});
    defer pf.close(io);
    const payload_size = (try pf.stat(io)).size;
    const of = try std.Io.Dir.cwd().openFile(io, out_path, .{ .mode = .read_write });
    defer of.close(io);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var rbuf: [64 * 1024]u8 = undefined;
    var off: u64 = stub_size;
    while (true) {
        const n = try pf.readPositionalAll(io, &rbuf, off - stub_size);
        if (n == 0) break;
        try of.writePositionalAll(io, hasher_peek(&hasher, rbuf[0..n]), off);
        off += n;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    if (key_path) |kp_path| {
        var seed: [32]u8 = undefined;
        {
            const kf = try std.Io.Dir.cwd().openFile(io, kp_path, .{});
            defer kf.close(io);
            const got = try kf.readPositionalAll(io, &seed, 0);
            if (got != 32) return error.InvalidSecretKey;
        }
        const kp = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed);
        var footer: [120]u8 = undefined;
        @memcpy(footer[0..8], "NEOFPKG2");
        std.mem.writeInt(u64, footer[8..16], stub_size, .little);
        std.mem.writeInt(u64, footer[16..24], payload_size, .little);
        @memcpy(footer[24..56], &digest);
        const sig = try kp.sign(footer[0..56], null);
        @memcpy(footer[56..120], &sig.toBytes());
        try of.writePositionalAll(io, &footer, stub_size + payload_size);
        std.debug.print("[setup] {s} = stub {d} + payload {d} + signed NEOFPKG2 footer (pub {x})\n", .{ out_path, stub_size, payload_size, kp.public_key.toBytes() });
    } else {
        var footer: [56]u8 = undefined;
        @memcpy(footer[0..8], "NEOFPKG1");
        std.mem.writeInt(u64, footer[8..16], stub_size, .little);
        std.mem.writeInt(u64, footer[16..24], payload_size, .little);
        @memcpy(footer[24..56], &digest);
        try of.writePositionalAll(io, &footer, stub_size + payload_size);
        std.debug.print("[setup] {s} = stub {d} + payload {d} + footer (NEOFPKG1 unsigned)\n", .{ out_path, stub_size, payload_size });
    }
    _ = alloc;
}

fn hasher_peek(h: *std.crypto.hash.sha2.Sha256, data: []const u8) []const u8 {
    h.update(data);
    return data;
}

fn cmdUnpack(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 3) return error.InvalidArgs;
    var a = try pkg.open(alloc, io, args[1], .{});
    defer a.deinit();
    _ = try pkg.extract(&a, io, args[2], null);
    std.debug.print("[unpack] {s} -> {s}: {d} entries\n", .{ args[1], args[2], a.entries.len });
}

fn runSevenZipXz(alloc: std.mem.Allocator, io: std.Io, sevenzip: []const u8, tmp_xz: []const u8, tmp_raw: []const u8) !void {
    const run = std.process.run(alloc, io, .{
        .argv = &.{ sevenzip, "a", "-txz", "-mx=7", "-mmt=off", "-y", tmp_xz, tmp_raw },
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    }) catch |err| {
        std.debug.print("failed to run 7-Zip ({s}): {s}\n", .{ sevenzip, @errorName(err) });
        return err;
    };
    defer alloc.free(run.stdout);
    defer alloc.free(run.stderr);
    switch (run.term) {
        .exited => |code| if (code != 0) {
            std.debug.print("7-Zip failed ({d}): {s}\n", .{ code, run.stderr });
            return error.SevenZipFailed;
        },
        else => return error.SevenZipFailed,
    }
}

fn cmdMakePatch(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 4) return error.InvalidArgs;
    const old_dir_path = args[1];
    const new_dir_path = args[2];
    const out_path = args[3];
    var sevenzip: []const u8 = "C:\\Program Files\\7-Zip\\7z.exe";
    var i: usize = 4;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--sevenzip") and i + 1 < args.len) {
            i += 1;
            sevenzip = args[i];
        } else return error.InvalidArgs;
    }

    var old_root = try std.Io.Dir.cwd().openDir(io, old_dir_path, .{ .iterate = true });
    defer old_root.close(io);
    var new_root = try std.Io.Dir.cwd().openDir(io, new_dir_path, .{ .iterate = true });
    defer new_root.close(io);

    var old_list: std.ArrayList([]u8) = .empty;
    defer {
        for (old_list.items) |p| alloc.free(p);
        old_list.deinit(alloc);
    }
    try collectDir(alloc, io, &old_root, "", &old_list);
    std.mem.sort([]u8, old_list.items, {}, pathLess);

    var new_list: std.ArrayList([]u8) = .empty;
    defer {
        for (new_list.items) |p| alloc.free(p);
        new_list.deinit(alloc);
    }
    try collectDir(alloc, io, &new_root, "", &new_list);
    std.mem.sort([]u8, new_list.items, {}, pathLess);

    var old_set: std.StringHashMapUnmanaged(void) = .empty;
    defer old_set.deinit(alloc);
    for (old_list.items) |p| try old_set.put(alloc, p, {});

    var new_set: std.StringHashMapUnmanaged(void) = .empty;
    defer new_set.deinit(alloc);
    for (new_list.items) |p| try new_set.put(alloc, p, {});

    var remove_buf: std.ArrayList(u8) = .empty;
    defer remove_buf.deinit(alloc);
    var removed_count: usize = 0;
    for (old_list.items) |p| {
        if (!new_set.contains(p)) {
            try remove_buf.appendSlice(alloc, p);
            try remove_buf.append(alloc, '\n');
            removed_count += 1;
        }
    }

    // Build sorted candidate list (including synthesized remove.txt when files were deleted).
    const PlanItem = struct { path: []const u8, is_remove_txt: bool };
    var items: std.ArrayList(PlanItem) = .empty;
    defer items.deinit(alloc);
    for (new_list.items) |p| {
        if (removed_count > 0 and std.mem.eql(u8, p, "remove.txt")) continue;
        try items.append(alloc, .{ .path = p, .is_remove_txt = false });
    }
    if (removed_count > 0) {
        try items.append(alloc, .{ .path = "remove.txt", .is_remove_txt = true });
    }
    std.mem.sort(PlanItem, items.items, {}, struct {
        fn less(_: void, a: PlanItem, b: PlanItem) bool {
            return std.mem.order(u8, a.path, b.path) == .lt;
        }
    }.less);

    const tmp_raw = try std.fmt.allocPrint(alloc, "{s}.raw.tmp", .{out_path});
    defer alloc.free(tmp_raw);
    const tmp_xz = try std.fmt.allocPrint(alloc, "{s}.xz.tmp", .{out_path});
    defer alloc.free(tmp_xz);
    defer std.Io.Dir.cwd().deleteFile(io, tmp_raw) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, tmp_xz) catch {};

    var entries: std.ArrayList(patch.Entry) = .empty;
    defer {
        for (entries.items) |e| alloc.free(e.path);
        entries.deinit(alloc);
    }
    var stats = patch.DiffStats{};
    {
        const raw_file = try std.Io.Dir.cwd().createFile(io, tmp_raw, .{});
        defer raw_file.close(io);

        for (items.items) |it| {
            if (it.is_remove_txt) {
                var hasher = std.crypto.hash.sha2.Sha256.init(.{});
                hasher.update(remove_buf.items);
                var digest: [32]u8 = undefined;
                hasher.final(&digest);
                try raw_file.writeStreamingAll(io, remove_buf.items);
                try entries.append(alloc, .{
                    .path = try alloc.dupe(u8, it.path),
                    .mode = .full,
                    .target_size = remove_buf.items.len,
                    .target_sha256 = digest,
                });
                stats.entries += 1;
                stats.full_entries += 1;
                stats.raw_stream_bytes += remove_buf.items.len;
                stats.target_total_bytes += remove_buf.items.len;
                continue;
            }

            const native = try pkg.allocatorToNativePath(alloc, it.path);
            defer alloc.free(native);
            const new_full = try std.fs.path.join(alloc, &.{ new_dir_path, native });
            defer alloc.free(new_full);
            const new_st = try std.Io.Dir.cwd().statFile(io, new_full, .{});
            const new_sha = try pkg.hashFile(io, new_full);

            const has_old = old_set.contains(it.path);
            if (has_old) {
                const old_full = try std.fs.path.join(alloc, &.{ old_dir_path, native });
                defer alloc.free(old_full);
                const old_st = try std.Io.Dir.cwd().statFile(io, old_full, .{});
                const old_sha = try pkg.hashFile(io, old_full);
                if (old_st.size == new_st.size and std.mem.eql(u8, &old_sha, &new_sha)) {
                    continue; // Identical file: omitted entirely.
                }
                if (old_st.size <= patch.max_single_file_diff and new_st.size <= patch.max_single_file_diff) {
                    const base_bytes = try std.Io.Dir.cwd().readFileAlloc(io, old_full, alloc, .limited(@intCast(patch.max_single_file_diff)));
                    defer alloc.free(base_bytes);
                    const target_bytes = try std.Io.Dir.cwd().readFileAlloc(io, new_full, alloc, .limited(@intCast(patch.max_single_file_diff)));
                    defer alloc.free(target_bytes);
                    var diff = try patch.computeDiff(alloc, base_bytes, target_bytes);
                    defer diff.deinit(alloc);
                    if (diff.isBeneficial(target_bytes.len)) {
                        const wrote = try patch.writeOps(io, raw_file, &diff, target_bytes);
                        try entries.append(alloc, .{
                            .path = try alloc.dupe(u8, it.path),
                            .mode = .patch,
                            .target_size = new_st.size,
                            .target_sha256 = new_sha,
                            .base_size = old_st.size,
                            .base_sha256 = old_sha,
                            .op_count = @intCast(diff.ops.items.len),
                        });
                        stats.entries += 1;
                        stats.patched_entries += 1;
                        stats.copied_bytes += diff.copied_bytes;
                        stats.literal_bytes += diff.literal_bytes;
                        stats.raw_stream_bytes += wrote;
                        stats.target_total_bytes += new_st.size;
                        continue;
                    }
                }
            }

            // Emit full raw bytes (brand-new file, oversized file, or non-beneficial diff).
            const sf = try std.Io.Dir.cwd().openFile(io, new_full, .{});
            defer sf.close(io);
            const wrote = try copyStream(io, sf, raw_file, null, null);
            try entries.append(alloc, .{
                .path = try alloc.dupe(u8, it.path),
                .mode = .full,
                .target_size = new_st.size,
                .target_sha256 = new_sha,
            });
            stats.entries += 1;
            stats.full_entries += 1;
            stats.raw_stream_bytes += wrote;
            stats.target_total_bytes += new_st.size;
        }
    }

    try runSevenZipXz(alloc, io, sevenzip, tmp_xz, tmp_raw);
    const index_blob = try patch.serializeIndex(alloc, entries.items);
    defer alloc.free(index_blob);

    const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer out_file.close(io);
    var hdr: [patch.fixed_header_len]u8 = undefined;
    patch.writeHeader(&hdr, entries.items.len, index_blob.len, stats.raw_stream_bytes);
    try out_file.writeStreamingAll(io, &hdr);
    try out_file.writeStreamingAll(io, index_blob);

    const xf = try std.Io.Dir.cwd().openFile(io, tmp_xz, .{});
    defer xf.close(io);
    const xz_len = try copyStream(io, xf, out_file, null, null);
    std.debug.print("[make-patch] {s}: entries={d} (patched={d}, full={d}, removed={d}) copied={d} lit={d} raw={d} index={d} xz={d} file={d}\n", .{
        out_path,
        stats.entries,
        stats.patched_entries,
        stats.full_entries,
        removed_count,
        stats.copied_bytes,
        stats.literal_bytes,
        stats.raw_stream_bytes,
        index_blob.len,
        xz_len,
        patch.fixed_header_len + index_blob.len + xz_len,
    });
}

fn cmdApplyPatch(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 4) return error.InvalidArgs;
    var parch = try patch.open(alloc, io, args[1]);
    defer parch.deinit();
    const bytes = try patch.apply(&parch, io, args[2], args[3], null);
    std.debug.print("[apply-patch] {s} -> {s}: {d} entries, {d} bytes\n", .{ args[1], args[3], parch.entries.len, bytes });
}

fn cmdVersion(alloc: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    if (args.len < 4) return error.InvalidArgs;
    const build = try std.fmt.parseInt(u64, args[3], 10);
    const body = try std.fmt.allocPrint(alloc, "{{\"version\":\"{s}\",\"build\":{d}}}\n", .{ args[2], build });
    defer alloc.free(body);
    const f = try std.Io.Dir.cwd().createFile(io, args[1], .{});
    defer f.close(io);
    try f.writeStreamingAll(io, body);
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len < 2) {
        std.debug.print("{s}", .{usage});
        return error.InvalidArgs;
    }
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "keygen")) {
        try cmdKeygen(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "sign")) {
        try cmdSign(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "pack")) {
        try cmdPack(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "make-installer")) {
        try cmdMakeInstaller(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "unpack")) {
        try cmdUnpack(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "make-patch")) {
        try cmdMakePatch(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "apply-patch")) {
        try cmdApplyPatch(alloc, io, args[1..]);
    } else if (std.mem.eql(u8, cmd, "version")) {
        try cmdVersion(alloc, io, args[1..]);
    } else {
        std.debug.print("{s}", .{usage});
        return error.InvalidArgs;
    }
}
