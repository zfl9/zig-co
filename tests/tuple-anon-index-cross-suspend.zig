const std = @import("std");
// Anonymous tuple element read across a suspend: t[0] reads 5 and after the suspend t[0] is still
// the constant tuple value ->
// snapshot semantics agree; expect 5005.
z_fn job() u32 {
    const t = .{ @as(u32, 5), @as(u32, 9) };
    const v = t[0];
    @yield();
    const result = v * 1000 + t[0];
    if (result != 5005) @panic("tuple anon index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5005) @panic("wrong result");
}
