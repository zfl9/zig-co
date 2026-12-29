// `@atomicLoad` of a global across a suspend: the loaded value is snapshotted into a frame slot and
// read back after the yield. Expect g = 5 -> 6.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 5;
zfn job() u32 {
    var v: u32 = @atomicLoad(u32, &g, .monotonic);
    @yield();
    v += 1;
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL atomic-load-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok atomic-load-cross: {d}\n", .{got});
}
