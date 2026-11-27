// The yield resume value's two placements, and the loop shapes that make the placement decision
// dangerous.
//
// A yield's resume value comes from the driver: it stores the argument into the task's `.resuming`
// payload before dispatching. A read that happens before the next suspension therefore reads it in
// place and needs no slot at all, the direct placement; only a read that crosses a further suspension
// needs a slot in the frame, because the next resume overwrites the `.resuming` payload and a copy is
// the only thing that outlives it. The decision is the same one the call result and the container
// slot take, so the same criterion decides it.
//
// `yield_same_segment` reads its value in the segment the driver wrote it, so no slot is needed;
// `yield_crossing` reads its first value only after a second yield, so that slot stays in the frame
// while the second one does not. The loop cases are the ones a per-iteration reuse can get wrong: the
// driver writes the payload again on every resume, so a value read inside one iteration is still safe,
// while a value whose read crosses the iteration's second yield is not. `call_result_loop_crossing` is
// the same distinction one delivery over, for a call result: the first callee's value is read after
// the second callee has run, so a stack slot would hand the reader a word from a later drive.
//
// The placement-reach gate reads the counts this file prints and fails when a placement reports no
// slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    if (try drive(alloc, yield_same_segment, .{}, 4) != 5) return error.YieldSameSegmentWant5;
    if (try drive(alloc, yield_crossing, .{}, 4) != 5) return error.YieldCrossingWant5;
    if (try drive(alloc, yield_loop_same_segment, .{3}, 7) != 21) return error.YieldLoopSameSegmentWant21;
    if (try drive(alloc, yield_loop_crossing, .{3}, 7) != 21) return error.YieldLoopCrossingWant21;
    if (try drive(alloc, call_result_loop_crossing, .{3}, 0) != 24) return error.CallResultLoopCrossingWant24;
}
