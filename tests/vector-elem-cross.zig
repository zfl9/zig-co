const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: a @Vector(4,u32) local element snapshot read across a suspend plus a write back.
// Expect: the normal 204 (v[1]=2 snapshot, v[1]=9, v[3]=4).
zfn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const x = v[1];
    v[1] = 9;
    _ = @yield();
    return x * 100 + v[3];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 204) {
        std.debug.print("FAIL p03-vector-elem-cross: got {d} want 204\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p03-vector-elem-cross: {d}\n", .{got});
}
