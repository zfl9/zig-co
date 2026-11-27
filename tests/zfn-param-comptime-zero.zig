// Comptime parameters are the other axis: they are resolved at instantiation and never reach the
// frame at all, regardless of their type's values. This is the control that keeps the single-value
// slot rule from leaking into comptime positions.
// Coverage: zero-bit comptime type/value arguments coexist with one runtime u32, which keeps slot 0.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn mixed(comptime e: Empty, comptime T: type, comptime v: void, x: u32) u32 {
    _ = @yield();
    _ = e;
    _ = v;
    if (T != void) return 0;
    return x + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, mixed, .{ Empty{}, void, {}, 41 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 42) return error.Want42;
}
