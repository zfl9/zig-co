const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};
// An explicit error set E!T return -- not anyerror inference
const E = error{ Foo, Bar };
zfn f(comptime T: type, v: T) E!T {
    _ = @yield();
    if (v == 0) return error.Foo;
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, f, .{ u32, @as(u32, 5) });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if ((t1.state.done catch 0) != 5) return error.Want5;
    const t2 = try @spawn(a, f, .{ u32, @as(u32, 0) });
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != error.Foo) return error.WantFoo;
}
