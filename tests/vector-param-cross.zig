const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A vector argument crossing a suspend point: the caller stores it into the child frame's parameter
// slot and the callee reads it back from there, so both ends write and read frame-owned storage
// that only guarantees byte alignment. The result is a vector as well, which pins the result
// pointer on the way back.
zfn inner(v: @Vector(4, u32)) @Vector(4, u32) {
    _ = @yield();
    return .{ v[0] + 1, v[1] + 2, v[2] + 3, v[3] + 4 };
}
zfn job() u32 {
    var v: @Vector(4, u32) = .{ 10, 20, 30, 40 };
    _ = &v;
    const r = zcall inner(v);
    return r[0] * 100000 + r[3];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // {10, 20, 30, 40} -> {11, 22, 33, 44} -> 11 * 100000 + 44
    if (task.state.done != 1100044) return error.Want1100044;
    std.debug.print("ok {d}\n", .{task.state.done});
}
