const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A vector argument crossing the spawn: the drive layer copies it from plain code into the child
// frame's parameter slot, which is frame-owned storage with byte alignment only.
z_fn inner(v: @Vector(4, u32)) u32 {
    _ = @yield();
    return v[0] + v[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var v: @Vector(4, u32) = .{ 100, 200, 300, 400 };
    _ = &v;
    const rt = try @spawn(alloc, inner, .{v});
    while (rt.state == .yielded) @resume(rt, .{});
    // 100 + 400
    if (rt.state.done != 500) return error.Want500;
    std.debug.print("ok {d}\n", .{rt.state.done});
}
