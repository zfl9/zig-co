// error: enum 'builtin.CallModifier' has no member named 'z_call'
// Companion to rej-call-zmodifier.zig: the unquoted spelling `.z_call` never reaches Sema,
// because `z_call` is a keyword and the parser rejects it first, leaving the Sema modifier
// path untested. The quoted spelling `.@"z_call"` parses as an enum literal and reaches
// @call's modifier interpretation, where the operand type is std.builtin.CallModifier --
// z_call is not a member there (the z syntax is a keyword, not a modifier), so this case
// pins the rejection at the Sema level. The z_fn body carries @yield so the spec 1.1
// must-contain rule and the "z_fn bans ordinary calls" rule do not preempt the modifier
// diagnostic (single cause: the modifier itself; error recovery afterwards additionally
// trips the z_lower marker backstop, which is noise, not the verdict).
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

z_fn mid() u32 {
    _ = @yield();
    return @call(.@"z_call", leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
