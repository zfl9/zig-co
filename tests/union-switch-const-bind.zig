// A union(enum) value parameter plus a switch capture-arm result bound to a const across a
// suspend: replay reads the persistent operand (a parameter or literal) and the prong has no
// call/store/suspend with no escaping break. Expect 6.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const U = union(enum) { a: u32, b: f32 };
zfn job(u: U) u32 {
    const v = switch (u) {
        .a => |x| x,
        .b => 0,
    };
    @yield();
    return v + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{@as(U, .{ .a = 5 })});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL union-param: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok union-param: {d}\n", .{got});
}
