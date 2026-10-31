// The single-valued first parameter through `zcall`: the child frame is set up before the call and
// its arguments are read back after the continuation label, so both the setup stores and the reload
// loop have to skip the parameter that has no slot.
// Coverage: child-call setup and resume reload share one slot cursor independent of the declared
// argument position.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn headEmpty(e: Empty, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

zfn caller() u32 {
    return zcall headEmpty(Empty{}, 10);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, caller, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
