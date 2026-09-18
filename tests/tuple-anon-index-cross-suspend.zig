const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Anonymous tuple element read across a suspend: t[0] reads 5 and after the suspend t[0] is still
// the constant tuple value ->
// snapshot semantics agree; expect 5005.
z_fn job() u32 {
    const t = .{ @as(u32, 5), @as(u32, 9) };
    const v = t[0];
    _ = @yield();
    const result = v * 1000 + t[0];
    if (result != 5005) @panic("tuple anon index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5005) return error.WrongResult;
}
