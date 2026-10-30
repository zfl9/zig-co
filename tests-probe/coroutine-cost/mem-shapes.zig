// [coroutine cost: per-task memory] Resident bytes per task for three frame shapes under one
// allocator (minimal / medium / big). Run: ./work/tools/suites/run-coroutine-cost-probes.sh mem-shapes
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §4.1.
const std = @import("std");
const builtin = @import("builtin");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn minimal() u32 {
    _ = @yield();
    return 1;
}

zfn medium(seed: u32) u32 {
    var acc: u32 = seed;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        _ = @yield();
        acc +%= i;
    }
    return acc;
}

zfn big(seed: u32) u32 {
    var buf: [1024]u8 = undefined;
    buf[0] = @intCast(seed & 0xff);
    _ = @yield();
    return buf[0];
}

fn rssBytes() u64 {
    var buf: [256]u8 = undefined;
    const file = std.fs.openFileAbsolute("/proc/self/statm", .{}) catch return 0;
    defer file.close();
    const n = file.readAll(&buf) catch return 0;
    var it = std.mem.tokenizeAny(u8, buf[0..n], " \n");
    _ = it.next() orelse return 0;
    const resident = it.next() orelse return 0;
    const pages = std.fmt.parseInt(u64, resident, 10) catch return 0;
    return pages * std.heap.pageSize();
}

fn run(name: []const u8, alloc: std.mem.Allocator, count: usize, comptime f: anytype, args: anytype) !void {
    const tasks = try alloc.alloc(*@Task(), count);
    defer alloc.free(tasks);
    @memset(std.mem.sliceAsBytes(tasks), 0);
    const before = rssBytes();
    var spawned: usize = 0;
    for (tasks) |*slot| {
        slot.* = @spawn(alloc, f, args) catch break;
        spawned += 1;
    }
    const after = rssBytes();
    std.debug.print("{s}: tasks={d} alloc_size={d} per_task={d}\n", .{
        name, spawned, tasks[0].alloc_size, (after - before) / spawned,
    });
    for (tasks[0..spawned]) |t| {
        while (t.state == .yielded) @resume(t, .{});
        t.free(alloc);
    }
    std.mem.doNotOptimizeAway(tasks[0..spawned].len);
}

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const count = try std.fmt.parseInt(usize, args.next() orelse "200000", 10);
    const kind = args.next() orelse "s";
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = if (builtin.link_libc) blk: {
        if (kind[0] == 'c') break :blk std.heap.c_allocator;
        break :blk switch (kind[0]) {
            'g' => gpa.allocator(),
            's' => std.heap.smp_allocator,
            else => @panic("kind"),
        };
    } else switch (kind[0]) {
        'g' => gpa.allocator(),
        's' => std.heap.smp_allocator,
        else => @panic("kind: the 'c' row needs -lc"),
    };
    const shape = args.next() orelse "minimal";
    if (std.mem.eql(u8, shape, "minimal")) {
        try run("minimal", alloc, count, minimal, .{});
    } else if (std.mem.eql(u8, shape, "medium")) {
        try run("medium", alloc, count, medium, .{7});
    } else {
        try run("big", alloc, count, big, .{9});
    }
}
