const std = @import("std");
// An explicit error set E!T return -- not anyerror inference
const E = error{ Foo, Bar };
z_fn f(comptime T: type, v: T) E!T {
    @yield();
    if (v == 0) return error.Foo;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, @as(u32, 5) });
    while (@resume(r1) != 1) {}
    if ((r1.result catch 0) != 5) @panic("want 5");
    const r2 = try @spawn(a, f, .{ u32, @as(u32, 0) });
    while (@resume(r2) != 1) {}
    if (r2.result != error.Foo) @panic("want Foo");
}
