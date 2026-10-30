// [coroutine cost: alignment cap] A 64 KiB-aligned local forces the task allocation to
// 64 KiB alignment; this probe prints the head, the alignment the head records, and the
// requested bytes, which is the threshold the u16 alloc_align proposal would reject.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-align-cap
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §10.3.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Wide = struct { x: u32 align(65536) };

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
