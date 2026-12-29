// The yield resume value's two placements: `direct` when read in the segment where the driver
// wrote `.resuming`, and `frame` when a read crosses a further suspension (the next resume
// overwrites the payload). `yield_same_segment` reads directly; `yield_crossing` keeps its first
// value in a frame slot while the second stays direct. The loop cases cover per-iteration reuse:
// a read inside one iteration is safe, while a read crossing the iteration's second yield is not;
// `call_result_loop_crossing` is the same distinction for a call result. The placement-reach gate
// reads the counts this file prints.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn callee(v: u32) u32 {
    _ = @yield();
    return v * 2;
}

zfn yield_same_segment() u32 {
    const got = @yield();
    return got + 1;
}

zfn yield_crossing() u32 {
    const first = @yield();
    _ = @yield();
    return first + 1;
}

zfn yield_loop_same_segment(n: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const got = @yield();
        acc += got;
    }
    return acc;
}

zfn yield_loop_crossing(n: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const first = @yield();
        _ = @yield();
        acc += first;
    }
    return acc;
}

zfn call_result_loop_crossing(n: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const a = zcall callee(i + 1);
        const b = zcall callee(i + 1);
        acc += a + b;
    }
    return acc;
}

fn drive(alloc: std.mem.Allocator, comptime f: anytype, args: anytype, resume_arg: u32) !u32 {
    const task = try @spawn(alloc, f, args);
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, resume_arg);
    return task.state.done;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    if (try drive(alloc, yield_same_segment, .{}, 4) != 5) return error.YieldSameSegmentWant5;
    if (try drive(alloc, yield_crossing, .{}, 4) != 5) return error.YieldCrossingWant5;
    if (try drive(alloc, yield_loop_same_segment, .{3}, 7) != 21) return error.YieldLoopSameSegmentWant21;
    if (try drive(alloc, yield_loop_crossing, .{3}, 7) != 21) return error.YieldLoopCrossingWant21;
    if (try drive(alloc, call_result_loop_crossing, .{3}, 0) != 24) return error.CallResultLoopCrossingWant24;
}
