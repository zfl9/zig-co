const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The error half of an error union crossing a suspension point. Its sibling
// (erru-value-cross) covers a snapshot holding the payload; this one holds the error and overwrites
// the source with a payload afterwards, so a stale re-read gives 8 while the correct answer is 99.
// Together they pin both halves of the aggregate, which is where a union-shaped slot could go wrong.
zfn job() u32 {
    var p: error{Bad}!u32 = error.Bad;
    const q = p;
    p = 7;
    _ = @yield();
    const got = q catch 99;
    return got;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 99) {
        std.debug.print("FAIL erru-error-cross: got {d} want 99\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-error-cross: {d}\n", .{got});
}
