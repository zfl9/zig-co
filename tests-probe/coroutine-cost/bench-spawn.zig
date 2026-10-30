// [coroutine cost: task lifecycle] spawn + first drive + resume to terminal + Task.free,
// against a raw alloc/free of the same size. Run: ./work/tools/suites/run-coroutine-cost-probes.sh bench-spawn
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §5.6.
const std = @import("std");
const builtin = @import("builtin");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var sink: u64 = 0;

zfn worker(n: u32) u32 {
    _ = @yield();
    return n + 1;
}

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const count = try std.fmt.parseInt(usize, args.next() orelse "100000", 10);
    const mode = args.next() orelse "z";
    const kind = args.next() orelse "c";

    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    // The libc row is the comparison baseline; the suite runner links it where the probe
    // asks for it, and a direct `zig run` without -lc still builds the other allocators.
    const alloc = if (builtin.link_libc) blk: {
        if (kind[0] == 'c') break :blk std.heap.c_allocator;
        break :blk switch (kind[0]) {
            'g' => gpa.allocator(),
            's' => std.heap.smp_allocator,
            'a' => arena_state.allocator(),
            else => @panic("kind"),
        };
    } else switch (kind[0]) {
        'g' => gpa.allocator(),
        's' => std.heap.smp_allocator,
        'a' => arena_state.allocator(),
        else => @panic("kind: the 'c' row needs -lc"),
    };

    var timer = try std.time.Timer.start();
    if (std.mem.eql(u8, mode, "z")) {
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const t = try @spawn(alloc, worker, .{@as(u32, @intCast(i))});
            while (t.state == .yielded) @resume(t, .{});
            sink +%= t.state.done;
            t.free(alloc);
        }
    } else if (std.mem.eql(u8, mode, "raw0")) {
        // Width of the smallest z task: 32-byte head + 1-byte frame.
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const mem = try alloc.alignedAlloc(u8, .fromByteUnits(8), 33);
            sink +%= mem[0];
            alloc.free(mem);
        }
    } else {
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const mem = try alloc.alignedAlloc(u8, .fromByteUnits(8), 48);
            sink +%= mem[0];
            alloc.free(mem);
        }
    }
    const ns = timer.read();
    std.debug.print("mode={s} count={d} ns_total={d} ns_per_task={d} sink={d}\n", .{
        mode, count, ns, ns / count, sink & 1,
    });
}
