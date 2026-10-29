// Probe: the zcall site loop also stores a runtime `void` argument into the child frame, which is
// illegal AIR. Expected: run clean with done = 11. Current tree: CRASH
// (codegen/llvm.zig lowerValue: .void => unreachable).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn headVoid(v: void, x: u32) u32 {
    _ = @yield();
    _ = v;
    return x + 1;
}

zfn caller() u32 {
    return zcall headVoid({}, 10);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, caller, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
