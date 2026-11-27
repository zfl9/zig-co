const std = @import("std");
const Heap = @import("lib/Heap.zig");
// An ordinary call: const v = g(x); x written to 5 afterwards (g is pure).
// Semantics expect 2 (the V73 call-collection path should land in a value slot); recompute or a
// collection miss gives 10 or a REJECT.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
fn g(y: u32) u32 {
    return y * 2;
}
zfn job() u32 {
    var x: u32 = 1;
    const v = g(x);
    x = 5;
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
        std.debug.print("FAIL replay-fncall: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-fncall: {d}\n", .{got});
}
