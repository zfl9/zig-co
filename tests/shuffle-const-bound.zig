// A const-bound @shuffle result crossing a suspend, with no explicit frame slot.
// `vector-shuffle-splat.zig` forces its vectors into slots (`_ = &w;`), and its header used to claim
// that the const-bound shape is a graceful reject because the scanner cannot infer the type. That
// claim predates the shuffle_one/shuffle_two arms in `RefRewriter`, and `Air.typeOfIndex` answers for
// both tags, so the scanner does infer it: the shuffle result takes a frame slot like any other
// value and the post-suspend read sees the right lane. Expect: 40 (mask {3,2,1,0} selects v[3]).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    _ = &v;
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    _ = @yield();
    return w[0] * 10;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 40) {
        std.debug.print("FAIL shuffle-const-bound: got {d} want 40\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-const-bound: {d}\n", .{got});
}
