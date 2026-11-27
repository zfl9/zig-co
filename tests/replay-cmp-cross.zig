// `const b=x<10; x=50;` -> got 5
// want 2 (a comparison bin_op is recomputed too). A bool value binding suffers the same.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// comparison bin_op: const b = x < 10; x written to 50 afterwards.
// Semantics expect 2 (b=true snapshot); the recompute path gives 5.
zfn job() u32 {
    var x: u32 = 1;
    const b = x < 10;
    x = 50;
    _ = @yield();
    return if (b) 2 else 5;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL replay-cmp: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-cmp: {d}\n", .{got});
}
