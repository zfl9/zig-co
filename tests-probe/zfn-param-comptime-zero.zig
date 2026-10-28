// Control: comptime parameters of zero-bit value/type are frozen at instantiation and must never
// acquire a frame slot or a store/load. Expected: PASS now and after the fix (done = 42).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn mixed(comptime e: Empty, comptime T: type, comptime v: void, x: u32) u32 {
    _ = @yield();
    _ = e;
    _ = v;
    if (T != void) return 0;
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, mixed, .{ Empty{}, void, {}, 41 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 42) return error.Want42;
}
