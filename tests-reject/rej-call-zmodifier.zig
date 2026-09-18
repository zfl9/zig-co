// error: expected expression, found '.'
// The z_call modifier of @call is unsupported -- z_call is a keyword, not a CallModifier enum member.
// It is rejected at the syntax level (.z_call cannot parse as an expression), so the Sema graceful
// "use z_call / @spawn" rejection path is unreachable (a dead path). This pins the syntax rejection;
// the driver below follows the current z-pass API (two-argument @resume, t.state.done) and carries
// the unit's ztask_traits, so if this syntax error ever stops firing the next diagnostic is the intended
// semantic one instead of an arity/field mismatch.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

z_fn mid() u32 {
    return @call(.z_call, leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
