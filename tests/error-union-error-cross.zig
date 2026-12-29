const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// The error half of an error union crossing a suspension point. Its sibling
// (error-union-value-cross) covers a snapshot holding the payload; this one holds the error and overwrites
// the source with a payload afterwards, so a stale re-read gives 8 while the correct answer is 99.
// Together they pin both halves of the aggregate, which is where a union-shaped slot could go wrong.
zfn job() u32 {
    var p: error{Bad}!u32 = error.Bad;
    const q = p;
    p = 7;
    @yield();
    const got = q catch 99;
    return got;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 99) {
        std.debug.print("FAIL error-union-error-cross: got {d} want 99\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-union-error-cross: {d}\n", .{got});
}
