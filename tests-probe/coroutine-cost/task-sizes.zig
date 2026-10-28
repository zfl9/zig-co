// [coroutine cost: task bytes] Head size/offsets and the requested allocation bytes for three
// representative shapes. Run: ./work/tools/run-coroutine-cost-probes.sh task-sizes
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.1, §4.3.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { fd: u32, ev: u32 };
    pub const Queue = struct { next: ?*Queue, prev: ?*Queue };
};

var sink: u32 = 0;

// Minimal leaf: one suspension, no params, no locals that cross it.
z_fn minimal() u32 {
    _ = @yield();
    return 1;
}

// Params + locals that cross the suspension.
z_fn loop_task(rounds: u32, seed: u32) u32 {
    var acc: u32 = seed;
    var i: u32 = 0;
    while (i < rounds) : (i += 1) {
        const ev = @yield();
        acc +%= ev.fd;
    }
    return acc;
}

// Compositor: the child frame lives inline in this frame's child slot.
z_fn inner(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
z_fn park() void {
    _ = @yield();
}
z_fn outer(v: u32) u32 {
    const a = z_call inner(v);
    _ = z_call park();
    return a + 1;
}

fn report(name: []const u8, alloc: std.mem.Allocator, t: *@Task()) void {
    std.debug.print("{s}: alloc_size={d} alloc_align={d} head={d}\n", .{
        name, t.alloc_size, t.alloc_align, @as(u32, @sizeOf(@Task())),
    });
    while (t.state == .yielded) @resume(t, .{ .fd = 1, .ev = 2 });
    sink +%= t.state.done;
    t.free(alloc);
}

pub fn main() !void {
    const T = @Task();
    std.debug.print("head: size={d} align={d} entry={d} alloc_align={d} alloc_size={d} state={d} canceling={d} ctx={d}\n", .{
        @sizeOf(T),
        @alignOf(T),
        @offsetOf(T, "entry"),
        @offsetOf(T, "alloc_align"),
        @offsetOf(T, "alloc_size"),
        @offsetOf(T, "state"),
        @offsetOf(T, "canceling"),
        @offsetOf(T, "ctx"),
    });
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    report("minimal", alloc, try @spawn(alloc, minimal, .{}));
    report("loop_task", alloc, try @spawn(alloc, loop_task, .{ 3, 7 }));
    report("outer", alloc, try @spawn(alloc, outer, .{5}));
    std.debug.print("sink={d}\n", .{sink});
}
