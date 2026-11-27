const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: a @Vector(4,u32) local element snapshot read across a suspend plus a write back.
// Expect: the normal 204 (v[1]=2 snapshot, v[1]=9, v[3]=4).
zfn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const x = v[1];
    v[1] = 9;
    @yield();
    return x * 100 + v[3];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 204) {
        std.debug.print("FAIL p03-vector-elem-cross: got {d} want 204\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p03-vector-elem-cross: {d}\n", .{got});
}
