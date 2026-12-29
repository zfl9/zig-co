// A slice parameter across a suspend: read the snapshot value plus main's buffer after the yield,
// then write through the parameter. Expect 59 (5 * 10 + 9) with `buf[1] == 9`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job(sl: []u32) u32 {
    const v = sl[0];
    @yield();
    sl[1] = 9;
    return v * 10 + sl[1];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var buf: [2]u32 = .{ 5, 0 };
    const task = try @spawn(heap.allocator(), job, .{buf[0..]});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 59 or buf[1] != 9) {
        std.debug.print("FAIL slice-param-mutable-cross: got {d} buf[1]={d}\n", .{ got, buf[1] });
        return error.SnapshotViolation;
    }
    std.debug.print("ok slice-param-mutable-cross: {d} buf[1]={d}\n", .{ got, buf[1] });
}
