// [coroutine cost: working set] Round-robin resume over 10..100k live tasks.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh bench-round-robin
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.4, §5.5.
const std = @import("std");
const builtin = @import("builtin");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { ev: u32 };
};

var sink: u64 = 0;

zfn worker(rounds: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < rounds) : (i += 1) {
        const ev = @yield();
        acc +%= ev.ev;
    }
    return acc;
}

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const tasks_n = try std.fmt.parseInt(usize, args.next() orelse "1000", 10);
    const total = try std.fmt.parseInt(usize, args.next() orelse "2000000", 10);
    const kind = args.next() orelse "g";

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

    const tasks = try alloc.alloc(*@Task(), tasks_n);
    defer alloc.free(tasks);
    const rounds: u32 = 1000000;
    for (tasks) |*slot| slot.* = try @spawn(alloc, worker, .{rounds});

    var timer = try std.time.Timer.start();
    var done: usize = 0;
    var n: usize = 0;
    while (n < total) : (n += 1) {
        const idx = n % tasks_n;
        const t = tasks[idx];
        if (t.state == .yielded) {
            @resume(t, .{ .ev = 1 });
        } else {
            done += 1;
        }
    }
    const ns = timer.read();
    sink +%= done;
    std.debug.print("tasks={d} resumes={d} ns_total={d} ps_per_resume={d}\n", .{
        tasks_n, total, ns, ns * 1000 / total,
    });
    for (tasks) |t| while (t.state == .yielded) @resume(t, .{ .ev = 0 });
    for (tasks) |t| t.free(alloc);
    std.mem.doNotOptimizeAway(sink);
}
