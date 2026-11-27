const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// std.sort.block sorts an in-frame slice, rewrites it and reads across a suspend.
// Expect: 16 (1*10+6).
fn lt(_: void, a: u32, b: u32) bool {
    return a < b;
}
zfn job() u32 {
    var arr = [_]u32{ 4, 1, 3, 2 };
    std.sort.block(u32, &arr, {}, lt);
    const v = arr[0];
    arr = .{ 9, 8, 7, 6 };
    @yield();
    return v * 10 + arr[3];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 16) {
        std.debug.print("FAIL sort-slice-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok sort-slice-cross: {d}\n", .{got});
}
