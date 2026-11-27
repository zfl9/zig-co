// `const v=arr[0]*2; arr[0]=5;`
// -> a wrong value (elem_load combined with arithmetic also takes the recompute path -- anything
// but a pure load is recomputed).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// elem_load + arithmetic: const v = arr[0]*2; arr[0] written afterwards.
// Semantics expect 2; the recompute path gives 10.
zfn job() u32 {
    var arr: [2]u32 = .{ 1, 2 };
    const v = arr[0] * 2;
    arr[0] = 5;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL replay-elem-expr: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-elem-expr: {d}\n", .{got});
}
