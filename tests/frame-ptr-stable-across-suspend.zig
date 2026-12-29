const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Pointer stability inside the frame across a suspend: `p = &v` taken before the yield, then
// `p.* = 9` after it; reading `v` returns 9 through the same frame address. The pointer must not
// outlive the task because the scheduler reclaims frame memory with the task.
zfn job() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    @yield();
    p.* = 9;
    return v; // Writing through the in-frame pointer, v reads back 9
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 9) {
        std.debug.print("FAIL frame-ptr-stable: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok frame-ptr-stable: {d}\n", .{task.state.done});
}
