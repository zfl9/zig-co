const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V71 graduated: an element snapshot read through a pointer relay (const p=&arr; const v=p[2]),
// with arr[2] rewritten to 9 before the suspend -- snapshot semantics: v = 7 from definition time
// (7009). History: after V69
// silently produced the wrong value 9009 the guard rejected it; the V71 recognizer arm passed
// make_ptr_const through and the spill took effect.

// V69 probe graduated: an element snapshot read through a pointer relay (const p=&arr; const v=p[2]),
// with arr[2] rewritten before the suspend -- expects a graceful compile-time reject (snapshot violation).
// The guard chain (V69) drills completely along ptr_elem_val -> load -> bitcast -> field_ptr -> ...
// -> arg frame-derived
// roots, judges it a stack root (the task frame is writable) and, with a user write present, rejects it.
// It once silently produced 9009: v was refreshed at the boundary (reading the post-write 9 instead
// of the snapshot 7).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const p: [*]u32 = &arr;
    const v = p[2];
    arr[2] = 9;
    _ = @yield();
    return v * 1000 + p[2];
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 7009;
    if (task.state.done != expected) {
        std.debug.print("FAIL ptr-arith-snapshot: got {d} want 7009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptr-arith-snapshot: {d}\n", .{task.state.done});
}
