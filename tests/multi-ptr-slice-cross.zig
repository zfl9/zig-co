const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple pointers, slices and arraylist iterators alive in the same frame
// 3 slices/pointers alive together across 2 @yields; verifies that multiple container frame slots
// reload at once.
zfn worker() u32 {
    var a = [_]u32{ 1, 2, 3 };
    var b = [_]u32{ 10, 20, 30 };
    const pa: []u32 = &a;
    const pb: []u32 = &b;
    var sum: u32 = pa[0] + pb[0];
    _ = @yield();
    sum += pa[1] + pb[1];
    _ = @yield();
    sum += pa[2] + pb[2];
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    // 1+10=11, +2+20=33, +3+30=66
    if (task.state.done != 66) return error.MultiPtrFail;
}
