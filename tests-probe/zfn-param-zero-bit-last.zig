// Control: a zero-bit parameter in the last position is accidentally correct today because the
// mis-addressed slot holds no bytes. It must stay correct after the frame-slot fix.
// Expected: PASS now and after the fix (done = 11).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn tailEmpty(x: u32, e: Empty) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, tailEmpty, .{ 10, Empty{} });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
