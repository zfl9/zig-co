const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V72 graduated: local array elements pointing at each other plus a slice relay across a suspend --
// s[0].link.?.val=3
// (arr[2]) and the two-hop chain link.?.link.?.val=20 (arr[1] rewritten after the suspend).
// The slice base and the element pointers address the same frame, consistently across the suspend.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const N = struct { val: u32, link: ?*N = null };
zfn job() u32 {
    var arr = [3]N{ N{ .val = 1 }, N{ .val = 2 }, N{ .val = 3 } };
    arr[0].link = &arr[2];
    arr[2].link = &arr[1];
    const s: []N = &arr;
    _ = @yield();
    arr[1].val = 20;
    return s[0].link.?.val * 100 + s[0].link.?.link.?.val;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 320) {
        std.debug.print("FAIL selfref-slice: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok selfref-slice: {d}\n", .{task.state.done});
}
