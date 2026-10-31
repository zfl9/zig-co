// error: expected expression, found '.'
// The zcall modifier of @call is unsupported -- zcall is a keyword, not a CallModifier enum member.
// It is rejected at the syntax level (.zcall cannot parse as an expression), so the Sema graceful
// "use zcall / @spawn" rejection path is unreachable (a dead path). This pins the syntax rejection;
// the driver below follows the current z-dialect API (two-argument @resume, t.state.done) and carries
// the unit's ZTaskContext, so if this syntax error ever stops firing the next diagnostic is the intended
// semantic one instead of an argument-count/field mismatch.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

zfn mid() u32 {
    return @call(.zcall, leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
