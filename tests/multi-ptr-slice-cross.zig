const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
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
    @yield();
    sum += pa[1] + pb[1];
    @yield();
    sum += pa[2] + pb[2];
    return sum;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    // 1+10=11, +2+20=33, +3+30=66
    if (task.state.done != 66) return error.MultiPtrFail;
}
