const std = @import("std");
// V71 graduated: an element snapshot read through a pointer relay (const p=&arr; const v=p[2]),
// with arr[2] rewritten to 9 before the suspend -- snapshot semantics: v = 7 from definition time
// (7009). History: after V69
// silently produced the wrong value 9009 the guard rejected it; the V71 recognizer arm passed
// make_ptr_const through and promotion took effect.

// V69 probe graduated: an element snapshot read through a pointer relay (const p=&arr; const v=p[2]),
// with arr[2] rewritten before the suspend -- expects a graceful compile-time reject (snapshot violation).
// The guard chain (V69) drills completely along ptr_elem_val -> load -> bitcast -> field_ptr -> ...
// -> arg frame-derived
// roots, judges it a stack root (the task frame is writable) and, with a user write present, rejects it.
// It once silently produced 9009: v was refreshed at the boundary (reading the post-write 9 instead
// of the snapshot 7).
z_fn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const p: [*]u32 = &arr;
    const v = p[2];
    arr[2] = 9;
    @yield();
    return v * 1000 + p[2];
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 7009;
    if (rt.result != expected) {
        std.debug.print("FAIL ptr-arith-snapshot: got {d} want 7009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptr-arith-snapshot: {d}\n", .{rt.result});
}
