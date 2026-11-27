const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A vector argument crossing the spawn: the drive layer copies it from ordinary code into the child frame's
// parameter slot, which is frame-owned storage with byte alignment only.
zfn inner(v: @Vector(4, u32)) u32 {
    _ = @yield();
    return v[0] + v[3];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    var v: @Vector(4, u32) = .{ 100, 200, 300, 400 };
    _ = &v;
    const task = try @spawn(alloc, inner, .{v});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // 100 + 400
    if (task.state.done != 500) return error.Want500;
    std.debug.print("ok {d}\n", .{task.state.done});
}
