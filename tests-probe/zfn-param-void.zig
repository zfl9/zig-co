// Probe: a runtime `void` parameter must be a pure single value; storing it into the frame is
// illegal AIR. Expected: run clean with done = 11. Current tree: CRASH
// (codegen/llvm.zig lowerValue: .void => unreachable).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn headVoid(v: void, x: u32) u32 {
    _ = @yield();
    _ = v;
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, headVoid, .{ {}, 10 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
