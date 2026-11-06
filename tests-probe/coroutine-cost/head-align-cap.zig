// [coroutine cost: alignment cap] A 32 KiB-aligned local is the largest alignment the task
// head's u16 alloc_align can store (a power of two; 32768). This probe prints the head, the
// alignment the head records, and the requested bytes. The next power of two, 64 KiB, is refused
// at compile time; `tests-reject/rej-spawn-align-too-large.zig` pins that refusal.
// Run: ./work/suites/run-coroutine-cost.sh head-align-cap
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §6.2.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Wide = struct { x: u32 align(32768) };

zfn worker(seed: u32) u32 {
    var buf: Wide = .{ .x = seed };
    _ = @yield();
    buf.x +%= 1;
    return buf.x;
}

pub fn main() !void {
    const alloc = std.heap.smp_allocator;
    const task = try @spawn(alloc, worker, .{7});
    const head = @sizeOf(@Task());
    const frame_off = std.mem.alignForward(usize, head, task.alloc_align);
    std.debug.print(
        "head={d} alloc_align={d} alloc_size={d} frame_off={d} frame={d}\n",
        .{ head, task.alloc_align, task.alloc_size, frame_off, task.alloc_size - frame_off },
    );
    while (task.state == .yielded) @resume(task, .{});
    std.debug.print("result={d}\n", .{task.state.done});
    task.free(alloc);
}
