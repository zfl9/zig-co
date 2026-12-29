const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Local array elements pointing at each other plus a slice relay across a suspend: `s[0].link.?.val`
// is 3 (arr[2]) and the two-hop chain is 20 (arr[1] rewritten after the suspend). The slice base
// and element pointers address the same frame consistently across the suspension.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const N = struct { val: u32, link: ?*N = null };
zfn job() u32 {
    var arr = [3]N{ N{ .val = 1 }, N{ .val = 2 }, N{ .val = 3 } };
    arr[0].link = &arr[2];
    arr[2].link = &arr[1];
    const s: []N = &arr;
    @yield();
    arr[1].val = 20;
    return s[0].link.?.val * 100 + s[0].link.?.link.?.val;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 320) {
        std.debug.print("FAIL self-reference-array-slice-cross: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok self-reference-array-slice-cross: {d}\n", .{task.state.done});
}
