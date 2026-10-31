// error: @spawn args: expected 1 argument, found 2
// The third @spawn operand is the zfn's argument tuple. A zfn keeps three hidden parameters, so
// the count the diagnostic reports is the user-side one: the declared parameters minus those three.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(a: u32) u32 {
    _ = @yield();
    return a;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, leaf, .{ 1, 2 });
    _ = t;
}
